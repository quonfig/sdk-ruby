# Changelog

## Unreleased

## 3.1.0 - 2026-12-17

Minor release (3.1.0): reads qf2 (post-quantum, X-Wing) secrets beside qf1. Approved as a minor by Jeff (2026-12-17).

### Added

- **Reads qf2 (post-quantum, X-Wing) secrets (qfg-71so0.6, qf2 spec).** A `qf2:` value in `secrets/` decrypts beside qf1 values, with X-Wing (ML-KEM-768 + X25519) in place of X25519 and the same HKDF-SHA256 and AES-256-GCM. A keyset env var may hold `qf2-priv-` entries beside `qf1-priv-` entries; lookup is by keyset, format and fingerprint, and a qf1 key and a qf2 key with one fingerprint make the keyset `keyset_invalid`. Needs the openssl gem >= 4.1 on OpenSSL >= 3.5 (add `gem 'openssl', '>= 4.1'` to your Gemfile); the SDK adds no dependency and raises no minimum. It probes once per process, and on a runtime that cannot do X-Wing each qf2 value fails with `DecryptionError#code == "unsupported_runtime"` while qf1 values keep working; a well-formed `qf2-priv-` entry is then held, not used.

### Changed

- **A malformed `qf2-priv-` entry now makes its keyset `keyset_invalid` (qf2 spec 6.2).** 3.0.0 skipped any `qf2-priv-` entry with a warning; this release parses it, so a truncated paste that 3.0.0 ignored now fails every value on that keyset, qf1 values included. Check that each `qf2-priv-` entry is whole (52 characters) before upgrading. Entries of later formats (`qf3-priv-` and up) are still skipped with a warning.

## 3.0.0 - 2026-12-14

Major release (3.0.0): the old `decryptWith` secrets format is gone completely, so qf1 values in `secrets/` are the only secrets format. Approved as a major by Jeff (qfg-8seuf.29, 2026-12-03).

### BREAKING

- **Removed: `Quonfig::Encryption` (qfg-8seuf.29.10).** The class for the old `ct--iv--tag` format (`Encryption.generate_new_hex_key`, `#encrypt`, `#decrypt`), deprecated in 2.3.0 and unused by the SDK since then, is deleted. Code that still references it raises `NameError`.
- **Removed: `Quonfig::Value#decrypt_with` (qfg-8seuf.29.10).** The `Value` struct's members are now `type`, `value` and `confidential`; `Value.new(decrypt_with: ...)` raises `ArgumentError`.
- **Changed: a value that still carries `decryptWith` is no longer rejected (qfg-8seuf.29.10).** In 2.3.x such a value failed with `DecryptionError`. The SDK now neither reads nor checks the field: it is an unknown field, ignored like any other, and the value is returned as stored (a secret in `secrets/` still decrypts from its qf1 value). No key config is read. Telemetry redacts a value only when it is `confidential` or a secret; `decryptWith` alone no longer redacts. The 2026-11-30 production scan found no customer workspace holding `decryptWith` values, and `qfg verify` rejects new ones.

### Added

- **`DecryptionError#code` (qfg-8seuf.29.6).** The reader's error class name (for example `"key_not_held"`), or `nil` when there is none. It is not tied to the qf1 format, so a later secrets format can report its classes without a new accessor. `DecryptionError#qf1_code` stays as an alias and returns the same value.
- **A keyset env var may hold private keys of a newer secret format (qfg-0wbpl.6, spec qf1 6.2 step 4).** An entry matching `qfN-priv-<base64url>` with N of 2 or more (`qf2-priv-...`, `qf10-priv-...`) is skipped with one warning naming the keyset, the entry's position and its version prefix, never its body; the `qf1-priv-` entries beside it keep working. A keyset holding only such entries holds no qf1 keys, so a qf1 value on it fails with `qf1 key_not_held`. Every other entry that is not a qf1 private key (`qf0-`, `qf01-`, upper case, a public key, a bad character, an empty body) still makes the keyset `keyset_invalid`. 3.0.0 is the first sdk-ruby release that is safe to run with a qf2 key in its keyset env var.

### Upgrading from 2.x

- Replace any use of `Quonfig::Encryption` with qf1 secrets managed by the `qfg` CLI (`qfg secret ...`); the SDK only decrypts.
- Drop `decrypt_with:` from any `Quonfig::Value.new` call.
- Code that reads `DecryptionError#qf1_code` keeps working; new code should read `#code`.
- Code that relied on a leftover `decryptWith` value failing with `DecryptionError` must move that value to `secrets/` (the 2026-11-30 production scan found none).

### Other

- Integration tests regenerated from integration-test-data tag `v2026.12.10` (decryptWith cases dropped, qf1 future-entry vectors, pre-ready getter cases); every workflow's ITD pin moved to `v2026.12.10`.
- **Tests: every workflow runs integration-test-data `v2026.12.14`; the chaos harness implements `not_applicable` (Timeline rule 5).** The loader accepts the new expectation key and still rejects unknown keys and an unknown `when`. Case 7 (getter while a `wait` init is pending) now reports NOT_APPLICABLE with the YAML reason, counted on its own in the summary, because `Client.new` returns no client object until init decides. The probe no longer answers the caller's default (or `ready() == false`) when there is no client object: such a leaf fails. No SDK change.

## 2.3.1 - 2026-12-10

Performance release. Flag and config reads are faster and allocate far fewer objects. No behaviour or API change: every getter returns the same values, and telemetry sends the same payloads.

Measured on the integration-test-data bench scenarios (Ruby 3.3, no YJIT, per-call context), before -> after:

| Read | Objects per read, telemetry off | Objects per read, telemetry default | Time per read (rough) |
| --- | --- | --- | --- |
| Static flag | 51 -> 5 | 65 -> 7 | ~7.6 us -> ~4.3 us (telemetry off) |
| Targeted flag, catch-all | 161 -> 19 | 193 -> 24 | ~35.2 us -> ~23.5 us (telemetry default) |
| Weighted rollout | 200 -> 32 | | ~35.0 us -> ~23.8 us (telemetry off) |
| Log level, four-rule catch-all | 117 -> 19 | 157 -> 22 | ~28.2 us -> ~16.9 us (telemetry default) |

Object counts are exact. Times were measured on a shared, busy machine, so treat them as roughly 30-45% lower rather than precise figures.

- **CI: weekly benchmark workflow (qfg-hcu43.8).** `.github/workflows/bench.yaml` runs `bench/run.rb` against integration-test-data `bench/` (same pinned tag as every other workflow) on Ruby 3.4 every Monday at 11:00 UTC and on workflow_dispatch, uploads the JSON lines as an artifact (kept 90 days), writes a table to the run summary and posts the headline numbers to Slack. It records numbers only: it is not a PR check and gates nothing.
- **Tests: golden evaluation corpus replay (qfg-hcu43.4).** `test/golden/test_golden_corpus.rb` replays integration-test-data `corpus/golden-v1` (20,000 cases, 160,000 reads) through the public client with telemetry at default settings and asserts the SHA-256 of this SDK's canonical output stream equals a pin produced on unmodified 2.3.0 code. It is the safety net for the read-path performance work: a change that alters any output fails it. Differences from the corpus's reference outputs (sdk-go's answers) are written to a report and never fail the test; they are tracked on bead qfg-gqdob. `QUONFIG_GOLDEN_DUMP=path` writes the full output stream, `QUONFIG_GOLDEN_REPORT=path` sets where the report goes. No library code changed.
- **Tooling: benchmark runner (qfg-hcu43.4).** `bundle exec rake bench` (or `ruby -Ilib bench/run.rb`) runs the integration-test-data `bench/` scenarios through the public typed getters, telemetry off and at default settings, per-call and reused contexts, and prints one JSON line per scenario, case and mode (median ns/op and exact allocated objects per op). Not a CI gate.
- **Performance: typed-getter read path allocates about 80-85% fewer objects (qfg-hcu43.4).** On the integration-test-data bench scenarios (Ruby 3.3, per-call context) a read now allocates 19 objects instead of 117 for the four-rule log-level catch-all with telemetry off, and 22 instead of 157 with telemetry at default settings; the targeted-flag catch-all goes from 161 to 19 (off) and 193 to 24 (default). Config lookups no longer allocate (no splat Arrays or `Symbol#to_s` Strings), one-of lists are not rebuilt per read, regex patterns are compiled once, the read's `Quonfig::Context` is built once straight from the global and per-call contexts and shared with context telemetry, typed getters no longer build evaluation-summary arguments for log_level configs, context telemetry skips contexts whose shapes it has already recorded in the window, and weighted-rollout hashing no longer allocates Bignums. No public API, returned value or telemetry payload changed: the golden corpus pin is unchanged, and a differential test checks the flushed telemetry windows byte for byte. `test/test_allocation_guard.rb` now fails CI if a read allocates more than a per-Ruby-version ceiling.
- integration-test-data pin moved to tag `v2026.12.09` in every workflow (adds `bench/` and `corpus/golden-v1/`; nothing existing changed).

## 2.3.0 - 2026-11-30

- **Changed: secrets are read from `secrets/` in the qf1 format, and `decryptWith` is no longer read (qfg-8seuf.11).** Secrets are now documents in the workspace's `secrets/` directory (`type: "secret"`) whose values are `qf1:<KEYSET>:<fingerprint>:<payload>` strings, encrypted with X25519, HKDF-SHA256 and AES-256-GCM (spec `project/plans/secrets-qf1-spec.md`). The private keys come from the environment variable named by the keyset, `QUONFIG_KEYSET` or `QUONFIG_KEYSET_<NAME>`: one or more `qf1-priv-...` entries separated by commas. A secret is decrypted lazily, at the get that reads it; a missing or broken keyset, or a key the runtime does not hold, fails only those values with `Quonfig::Errors::DecryptionError` (your `default:` applies, as for any decryption failure) and never fails startup. Error messages name the config key, the qf1 error class (`qf1 key_not_held: ...`), the keyset and the fingerprints held and needed, and never key material, keyset values or plaintext; the new `DecryptionError#qf1_code` returns the class, so code can detect the failure without parsing text. An invalid keyset name in a stored value is reported by its length, never quoted. Datadir mode loads `secrets/` last, so a secret replaces a same-key document in `configs/` (a non-secret file in `secrets/` is skipped with a warning naming only its path); over the wire the SDK accepts `type: "secret"` entries. Telemetry reports a secret's evaluations with type `secret` and its value redacted over the stored ciphertext.
- **Changed: old-format `decryptWith` values no longer decrypt (qfg-8seuf.11).** A value that still carries `decryptWith` now fails with `Quonfig::Errors::DecryptionError` (its message names `decryptWith`; `qf1_code` is nil) instead of being decrypted, so a typed getter returns your `default:` or, with no default, follows `on_no_default`. Any `decryptWith` other than absent, nil or `""` fails, whatever its JSON type, and no key config is read. The old `ct--iv--tag` format, its key-config lookup and its cycle guard are gone from the read path. Move each such value to `secrets/` with the `qfg` CLI before upgrading. Plain `confidential` values and `provided` ENV_VAR values are unchanged. Approved as a minor by Jeff (qfg-8seuf.11, 2026-11-30; prod corpus scan 2026-11-30: 0 customer workspaces hold decryptWith values).
- **Deprecated: `Quonfig::Encryption`.** The SDK no longer calls it; it stays so code that references it keeps loading, and will be removed in a future major version.
- **Platform: reading secrets needs X25519 (Ruby 3.1+ with the openssl gem 3.0+ on OpenSSL 1.1.1+).** The gem already requires Ruby 3.2 (below), so the Ruby floor does not move again. On an OpenSSL build without X25519 (LibreSSL, an older openssl gem) the SDK still loads and serves every non-secret config; the first secret read fails with `DecryptionError` naming the requirement (`qf1 unsupported_platform`), as does each secret read when OpenSSL refuses X25519 at run time (FIPS mode).
- **Minimum version for secrets: 2.3.0, in both API (delivery) and datadir mode (qfg-8seuf.11).** Workspaces that store secrets in `secrets/` need quonfig 2.3.0 or newer. An older SDK reading a secret over the wire returns the raw `qf1:` string as the value; in datadir mode an older SDK never opens `secrets/`, so a key that exists only there is missing and a key that still has a copy in `configs/` serves that old copy. Upgrade every backend service that reads a secret before creating or migrating it.
- Integration tests regenerated from integration-test-data tag `v2026.11.30` (the 21 qf1 cases) (qfg-8seuf.11).
- **Changed: the gem now requires Ruby 3.2 or newer (`required_ruby_version >= 3.2`; it was `>= 3.0`).** Ruby 3.0 and 3.1 are end of life (3.1 since March 2025), and CI tests on 3.2, 3.3 and 3.4. Raising the floor also lets Dependabot resolve this repo's lockfile, since it resolves under the lowest Ruby the gemspec allows, and the locked activesupport 8 needs 3.2.

## 2.2.0 - 2026-10-29

- **Changed (edge case): the `*_details` getters and `evaluate_details` report a value that cannot be parsed as `error_code: "PARSE_ERROR"` (qfg-wg1n).** A malformed ENV_VAR value (an int config whose env var is `"twelve"`, a duration env var `"PT5S garbage"`) and, on the typed getters, a malformed stored int, double or duration (`"twelve"`, `"abc"`, `"PT0.5H"`) were reported as `TYPE_MISMATCH`; they are now `PARSE_ERROR`, the code OpenFeature uses for this case, with the same `reason: "ERROR"`, nil value, variant and `flag_metadata` as before. A value of another type (`get_int_details` on a string config) is still `TYPE_MISMATCH`. The new constant is `Quonfig::EvaluationDetails::ERROR_PARSE_ERROR`. Only the error code on these failure paths changes: the plain getters, `get_or_raise` and the raised errors (`EnvVarParseError`, `TypeMismatchError`) are unchanged, and `evaluate_details` still returns a malformed stored value as stored with a success reason. Code that compared `error_code` to `TYPE_MISMATCH` to detect a malformed value should also accept `PARSE_ERROR`. quonfig-openfeature 2.3.0 already passes `PARSE_ERROR` straight through. Tests: `test/test_parse_error_details.rb`.

## 2.1.0 - 2026-10-29

- **Added: `evaluate_details(key, context:)`, an untyped details read (qfg-177f).** It returns a `Quonfig::EvaluationDetails` whose `value` is the config's resolved value as stored, after ENV_VAR provision and decryption, with no type check or conversion: a duration comes back as its ISO 8601 text exactly as stored (`"PT90S"`, not milliseconds), a `string_list` as an Array, JSON as stored. The new `value_type` attribute names the stored type (`"duration"`, `"int"`, ...; `nil` when nothing resolved). Reason, variant, `flag_metadata`, error codes and telemetry are the same as the typed `*_details` getters, and it never raises. A malformed stored value (a duration `"30s"`) is returned as-is with a success reason; an unset or unparseable ENV_VAR is still `reason: "ERROR"`, as in the typed getters. Available on the client and on a `with_context` bound client. It matches sdk-go's `Client.EvaluateDetails` and is meant for OpenFeature providers and other callers that do their own typing. Existing getters are unchanged. Tests: `test/test_evaluate_details.rb`.
- **Fixed: `connection_state` no longer answers `:connected` before the SSE stream's first frame (qfg-fi1s).** On a network client with SSE on, the init fetch installs an envelope before the stream has delivered anything, and `connection_state` read that install as `:connected`. It now reports `:initializing` until the stream's first frame arrives (the connected edge), as the supervisor contract says ("after 200 headers, no frame" is initializing) and as sdk-go, sdk-java, sdk-net and sdk-python already do. Datadir clients and clients with `enable_sse: false` still read `:connected` once config is installed. Tests: `test/test_health_primitives.rb`, `test/test_sse_first_frame.rb` (Test 9a/9b now assert on the public getter).

## 2.0.0 - 2026-10-26

The typed-getter contract (qfg-zvyy), shared by every Quonfig SDK and pinned by
the integration-test-data matrix (`getter.contract.*`, tag `v2026.10.26`). A
typed read that cannot return a value of the getter's type no longer raises
past your `default:`; your default applies.

### UPGRADE to 2.0

1. **A failed read returns your `default:`.** In 1.x the typed getters raised
   even when you passed a `default:`: `get_int('k', default: 0)` on a string
   config raised `TypeMismatchError`, and any getter on an unset ENV_VAR or a
   secret that cannot be decrypted raised `MissingEnvVarError` /
   `DecryptionError`. In 2.0 the getter returns the default. This covers a
   value of another type, a malformed stored or ENV_VAR value, an unset ENV_VAR
   and a decryption failure. The untyped `get(key, default)` does the same for
   the failures it can see. Code that rescued these errors around a getter
   with a `default:` now gets the default instead.

2. **No default: `on_no_default` decides.** `:raise` (the default) still raises
   the error (`TypeMismatchError`, `EnvVarParseError`, `MissingEnvVarError`,
   `DecryptionError`), as in 1.x. Under `on_no_default: :return_nil` the getter
   now returns `nil` instead of raising.

3. **No string coercion.** A stored string is never a bool or a number:
   `get_bool` on a string `"false"` is a type mismatch, and `enabled?` on a
   string `"true"` is `false` (1.x returned `true`). Store values with the
   config type you read them with.

4. **Numbers convert only when exact.** `get_float` on an int config now
   returns the value (`30` -> `30.0`); 1.x raised `TypeMismatchError`.
   `get_int` on a double config returns the value when it is whole and within
   +/-(2^53-1) (`3.0` -> `3`); `3.9`, `1e300` and `2^53` are type mismatches,
   never truncated.

5. **Stricter types.** `get_json` reads json configs only, `get_string_list`
   string_list configs only, and `get_string` string and log_level configs
   only. In 1.x `get_json` returned any value and `get_string_list` accepted
   any array of strings.

6. **`enabled?` never raises.** It returns `false` for a missing key, a flag
   with no matching rule, a value that is not the bool `true`, and any
   resolution error (1.x raised `MissingEnvVarError` / `DecryptionError` and
   errors from a malformed value).

7. **One WARN per key.** A failed read that returns your default or `nil`, and
   `enabled?` returning `false` for one of the reasons above, log one WARN per
   key per client: `[quonfig] read of "<key>" returned no value: <reason>`. It
   names the key and the types, never the value. A wrong decryption key in
   production now degrades to your defaults with these WARNs. **If that must be
   fatal**, read without a `default:` on a client with `on_no_default: :raise`
   (the default), or use `get_or_raise`, which raises `MissingEnvVarError`,
   `EnvVarParseError` and `DecryptionError` even when you pass a `default:`.

### Changed

- **Major: typed getters (`get_string`, `get_int`, `get_float`, `get_bool`,
  `get_string_list`, `get_duration`, `get_json`, and the same on
  `BoundClient`) follow the contract above.** The 1.x identity bypass is gone:
  a value that happened to be `equal?` to the default skipped the type check,
  so `get_string('a_bool', default: true)` returned `true` with no error.
- **Major: `enabled?` is true only for the bool `true`.**
- **Major: `get(key, default)` returns the default on an unset ENV_VAR, a
  decryption failure or a malformed value.** A malformed stored duration read
  with no default now follows `on_no_default` (1.x returned `nil`).
- **`*_details`: a malformed value, stored or ENV_VAR, is `TYPE_MISMATCH`** (it
  was `GENERAL` for an ENV_VAR value), as in sdk-go. `get_int_details` /
  `get_float_details` follow the int <-> double rule.
- **`get_or_raise` raises `EnvVarParseError` on a malformed stored int or
  double** (1.x raised a bare `ArgumentError`).
- **A `decryptWith` key config that is missing, matches no rule or is empty now raises `DecryptionError`** (1.x raised a plain `Quonfig::Error`), so it counts as a decryption failure and the typed getters apply your default. `DecryptionError` is a `Quonfig::Error`, so `rescue Quonfig::Error` still catches it.
- **`TypeMismatchError` names the config's value type** (`... expected Integer,
  got a string value`) when the type is known.

### Tests

- All workflows run integration-test-data `v2026.10.26`, which adds the
  typed-getter matrix to `get.yaml`, `get_or_raise.yaml` and `enabled.yaml`.
  The typed `get_or_raise` cases call the typed getter on a client with
  `on_no_default: :raise` (Ruby's untyped `get_or_raise` cannot tell a
  wrong-type value from a found one); that generator change is
  quonfig/integration-test-data `ruby.ts`, see the PR for this release.
- `test/test_typed_getter_contract.rb` covers what the corpus cannot: the
  once-per-key WARN, `enabled?` never raising, int <-> double edges (NaN,
  infinity, 2^53), the Details error codes, and the untyped `get` /
  `get_or_raise`.

### Fixed

- **A config payload refused as older no longer pins its ETag (qfg-j7ui).** When a `/api/v2/configs` 200 is dropped by the reject-older guard because its generation is lower than the one held, the SDK no longer remembers its ETag. Before, if the server later repaired that same commit to a higher generation, every poll got a 304 and the client stayed on the old config until the next commit. The same already held for a generation-0 payload (qfg-9dxb.9). A same-generation re-delivery still keeps its ETag. Pinned by supervisor contract Test 11 (integration-test-data `v2026.10.27.1`).

### Docs

- **README note on forking servers during a delivery outage (qfg-6vno.24).** Under Startup failure: a forked worker rebuilds its own snapshot under the same `on_init_failure` mode, `:fail` raises until delivery heals, `:wait` blocks the first request, and frequent recyclers should use `:continue`. Links to the startup-failure docs page. No code change.

## 1.11.0 - 2026-10-23

- **Changed (minor): SSE events and config bodies have size caps (qfg-6vno.20.5, cross-SDK rule qfg-6vno.8).** One SSE event (any single line, and the joined lines of a multi-line `data:`) is capped at 4 MiB (4,194,304 bytes), and a 200 body from `/api/v2/configs` at 16 MiB (16,777,216 bytes). Before, both were read with no limit (1.8.0 noted "there is still no size cap"), so a broken proxy or a stream with no newline could grow memory without bound.
  - The SDK stops reading at the cap. It never reads the whole event or body and then measures it.
  - An oversized SSE event is not a frame. The connection counts as a failed attempt: the reconnect delay grows, the client reports not connected, and the fallback poller keeps config fresh over HTTP. Until an envelope arrives on the stream, a later connection that only sends keepalives does not report connected.
  - An oversized config body is a failed leg, handled like a 5xx. Nothing is installed, its ETag is not stored, and `last_successful_refresh` does not advance.
  - A non-2xx response from `/api/v2/configs` has its body read to at most 1 KiB, then the SDK stops reading. Before, a large error body (a proxy error page, or a 401 carrying many MiB) was read up to the 16 MiB cap, and a 401/403/404/410 with a body over 16 MiB was logged as an oversized 200 and missed by auth-class detection. The status now comes first, so that response counts as the auth status it is. The bounded config fetch runs on Net::HTTP directly so it can see the status before it reads the body; the URL, headers, proxy and timeouts are the same as before.
  - Each oversized episode logs one WARN that names the source and the cap in bytes. Repeats log at DEBUG. The caps are constants, not options. Contract: integration-test-data `v2026.10.22.2`, supervisor contract "Rule — size caps" and Test 10 cases 1-5, in `test/test_size_caps.rb`.
- **Added (minor): `Client#callback_errors_total(callback: nil)` (qfg-6vno.6.1, supervisor contract Test 5).** It counts each call of your `on_update` block that raised a `StandardError` (`quonfig_sdk_callback_errors_total{callback="on_config_update"}`). Pass `callback: 'on_config_update'` or `'on_connection_state_change'` for one label; with no argument it returns the sum. sdk-ruby has no connection-state callback, so `on_connection_state_change` is always 0. An unknown name raises `ArgumentError`. A callback raise is still caught and does not count in `worker_restart_total`; `connection_state` and `last_successful_refresh` do not change. The ERROR line (`[quonfig] onConfigUpdate callback raised: ...`) now includes the first 10 lines of the stack trace. Tests: `test/test_supervisor_callback_throw.rb`, `test/test_on_update_callback_recovery.rb`.
- **Fix (patch): `Client.new` no longer raises when `Dir.home` fails (qfg-7xlj).** With HOME unset and no passwd entry (some containers), `Dir.home` raises `ArgumentError`, which escaped client construction while dev context was enabled (the default). Dev context is now skipped instead, as in sdk-go. Test: `test/test_dev_context.rb`.
- **Tests: all workflows run integration-test-data `v2026.10.22.2`.** It adds the regex v1 `enabled` cases (`test/integration/test_enabled.rb` regenerated), the size-caps rule and Test 10, and changes chaos scenario 10 exp[0] to `callback_errors_total`. The chaos probe answers `sdkMetric('quonfig_sdk_callback_errors_total', callback=...)` from the SDK counter, and the scenario 10 `CHAOS_KNOWN_SKIPS` entry is gone, so that row is evaluated instead of SKIPPED.
- **Tests: the chaos harness reads every asserted value from the SDK, and both chaos suites run integration-test-data `v2026.10.21.1` (qfg-6vno.6, qfg-6vno.7).** The default-suite probe now reports `Client#connection_state` as-is (it used to invent `reconnecting`), the per-layer `worker_restart_total` counters and the SSE dial count straight from the SDK, and no longer counts a callback log line as a restart. A chaos step the rig cannot apply fails the scenario instead of printing a no-op. `scenarios-http-proxy/08` and the caught-`fail` init test are collected and reported SKIPPED with their reason, and scenario 00 (init-failure modes) runs. A new CI step (`scripts/check-itd-refs.sh`) fails when the workflows pin different integration-test-data refs. No SDK change.

## 1.10.0 - 2026-10-21

- **Fix (patch): the init deadline reason follows sdk-go (qfg-9p4i.17.14, design decision 10).** A new init attempt now starts whenever time remains before `init_timeout_ms`, however little. Before, a retry was skipped with under 250ms left and the boot was decided on the previous attempt, so an attempt that fails fast followed by a delivery that blackholes until the deadline raised `reason: :unavailable` where sdk-go raises `InitializationTimeoutError` (`reason: :timeout`). An attempt still in flight at the deadline decides the reason (`:timeout` only if none of its legs answered); a deadline that lands in the backoff is decided by the last completed attempt (`:timeout` only if every leg timed out). Test: `test/test_init_failure.rb`.
- **Fix (patch): init-failure conformance (qfg-9p4i.17.4).**
  - `init_timeout_ms` <= 0 now runs exactly one fetch attempt, lets it finish, then applies `on_init_failure`. Before, the attempt got a 1ms budget, so it was cut off before it could answer and the boot raised `InitializationTimeoutError` even against a healthy delivery.
  - Config-fetch log lines (including the per-leg lines logged during init) show `scheme://host:port`, never URL userinfo (`user:pass@`), and no longer log the body of a 401/403 response. A non-JSON 200 body no longer reaches the init error's `errors`. The wall-clock fetch timeout message also drops userinfo.
  - The unauthorized init line and error report the primary leg's status, not whichever leg answered first.
  - When the init deadline cuts off an attempt, the error summary keeps the errors of legs that already failed (e.g. `primary=...: HTTP 503`) instead of reporting every leg as "no response before initTimeout". Such an attempt counts as hung (`reason` `:timeout`) only if no leg failed fast; otherwise `reason` is `:unavailable`, as in sdk-go.
  - A connect timeout (`Net::OpenTimeout`, which Faraday wraps in `ConnectionFailed`) counts as a hung leg, so a blackholed delivery host raises `InitializationTimeoutError` (`reason` `:timeout`), as sdk-go does for a dial timeout.
- **UPGRADE (minor): `on_init_failure` takes `:fail`, `:wait` or `:continue` (qfg-9p4i.10).** `:fail` is the default, as `:raise` was, so a boot that cannot load config still raises. What changes for you:
  - `Client.new` now **retries** a fast failure (refused connection, DNS, 5xx) with a jittered 0.5s, 1s, 2s ... backoff until `init_timeout_ms` (default 10s) instead of raising on the first failed attempt. A boot during a short blip now succeeds, and a boot with delivery down raises after `init_timeout_ms`, not at once.
  - When every delivery leg rejects the SDK key (401/403/404/410) the init call does not wait: `:fail` raises at once, `:continue` returns at once.
  - The raised error is now `Quonfig::Errors::InitializationError` (`reason`: `:unavailable`, `:unauthorized` or `:timeout`; `errors`: the per-leg summary with hosts only). A hang still raises `Quonfig::Errors::InitializationTimeoutError`, now a subclass of it. **If you rescued `RuntimeError` around `Client.new`, rescue `Quonfig::Errors::InitializationError` instead**; it still descends from `StandardError` via `Quonfig::Error`.
  - New `:wait` keeps blocking and retrying with no upper bound. `:continue` (the new name for `:return`) returns a client over an empty store that keeps retrying in the background.
  - `:raise` and `:return` (and `ON_INITIALIZATION_FAILURE::RAISE` / `RETURN`) still work as deprecated aliases and log a one-time WARN. `Options#on_init_failure` now reads back the canonical value (`:fail` for `:raise`). An unknown value runs as `:fail` with a WARN.
- **Added (minor): `Client#wait_for_ready(timeout_ms: nil)`.** Blocks until the client has config; returns `true`, or `false` when the timeout runs out or the client is stopped. `ready?` is unchanged.
- **Changed (minor): init logging follows the cross-SDK contract.** A first failed attempt logs one WARN (`[quonfig] init: config not loaded yet, retrying until initTimeout (10s). primary=<host>: <error>; secondary=<host>: <error>`), then a WARN every 5s; the timeout logs one ERROR naming the options; a recovery logs `[quonfig] init recovered: ...` at WARN. A `:continue` client that is still not connected logs a WARN every 30s for 5 minutes, then every 5 minutes. The old `Initialization did not complete cleanly` line is gone. Hosts are logged, never the SDK key.
- **Fix (patch): a boot against refused legs no longer sometimes raises a timeout (qfg-9p4i.10).** When the init backoff ended a few ms before `init_timeout_ms`, the SDK started one more attempt with that few-ms budget; its Timeout guard fired mid-connect and the boot raised `InitializationTimeoutError` (`reason: :timeout`) instead of `InitializationError` with `reason: :unavailable` (about 1 boot in 40 with a 500ms timeout). A retry now starts only with at least 250ms left; otherwise the SDK waits out the deadline and decides on the last attempt's outcome. Test: `test/test_init_failure.rb`.
- **Added (minor): the `*_details` getters report `PROVIDER_NOT_READY` before config loads (qfg-9p4i.10, design B.3).** On a client with no config yet (`on_init_failure: :continue` before the background retry heals, or a caught init failure) `get_*_details` now return `reason: "ERROR"`, `error_code: "PROVIDER_NOT_READY"` (`Quonfig::EvaluationDetails::ERROR_PROVIDER_NOT_READY`) instead of `FLAG_NOT_FOUND`. `get(key, default)` still returns the default.
- **Changed (minor): init log lines (section C).** The progress WARN now fires every 5s through a long backoff, and the `:wait` timeout WARN fires at `init_timeout_ms` rather than after the attempt that straddles it. The auth line names the legs (`by primary and secondary`), and a heal through the stream names its leg (`via primary`) instead of `via stream`. With SemanticLogger, each init line carries the payload `event: "quonfig.init.<name>"` (`start`, `retrying`, `waiting`, `wait`, `failed`, `continue`, `unauthorized`, `not_connected`, `recovered`, `deprecated_alias`).
- **Fix (patch): a subclass of `Quonfig::Client` registers with the fork hook.** `register_instance` used the subclass's own (unset) registry and raised `NoMethodError` in `Client.new`.
- **Tests: unit and release tests now run integration-test-data `v2026.10.20`.** It adds the init-failure cases (fail by default, fail on refused/hung/401 legs, continue, and the `:raise`/`:return` aliases) and drops the Prefab-era keys. The chaos workflows stay on `v2026.10.16.2`.

## 1.9.0 - 2026-10-20

- **UPGRADE: SSE reports `connected` at the first frame, not at the 200 response (qfg-goi1.10.9).** A stream connection now counts as connected, for `connection_state`, the reconnect backoff and the fallback poller, only after it delivers its first valid frame: a config envelope or a keepalive. Before, it counted as soon as the 200 response headers arrived.
  - Against Quonfig's servers the headers and the first frame arrive together, so you should see no difference.
  - `connection_state` now reports `:disconnected` (then `:falling_back`) when the stream ends before any frame, where it used to keep reporting `:connected` on stale config; a keepalive now counts as a live stream, so a quiet workspace no longer starts fallback polling while its stream is healthy.
  - A connection that closes before any frame is now a failed attempt. The reconnect delay grows, the client reports disconnected, and the fallback poller takes over after its usual threshold.

  Before this change, a server that answered 200 and closed at once left the SDK on stale config indefinitely while `connection_state` reported `:connected`.
- **UPGRADE: may change returned values. Minor: one config that fails to load no longer raises out of every read of its key (qfg-krjt).** A config whose rule, criterion or default has the wrong shape (for example `rules: ["oops"]`, `criteria: "oops"` or `default: "oops"`), or whose weighted value has a `weight` that is not an integer (a string, float or null), used to install and then raise `NoMethodError` or `TypeError` out of `get`, `enabled?` and the typed getters on every read of that key. That entry is now skipped when the payload is decoded (HTTP, SSE or a datadir file) with a WARN naming its key, the rest installs, and the skipped key reads as not found (your default, `false` from `enabled?`, or `FLAG_NOT_FOUND` in the `*_details` getters). A payload whose every entry fails is still rejected (a failed fetch leg on HTTP, a dropped event on SSE, a load error in datadir mode), so it cannot install as an empty workspace. A weighted value with no `weight` now counts as 0 instead of raising. Matches sdk-go, sdk-node and sdk-python. Test: `test/test_malformed_config_skip.rb`.
- **Changed (minor): the first-frame rule in the SSE worker (qfg-goi1.10.43).** A keepalive (a comment-only block such as `: keepalive`) now resets the reconnect backoff to its initial delay and cancels the fallback poller's engage timer (or stops an engaged poller), like an envelope; it does not advance `last_successful_refresh`. A 200 stream that ends before its first frame now calls the internal `on_error` path (logged at WARN), so the poller engages at once if SSE never connected, or after 2x the poll interval following a mid-life drop. `connection_state` still stays `:connected` across a clean reconnect after a session that delivered a frame, but only until that next connection either delivers its own first frame or ends without one. Contract: integration-test-data `v2026.10.16.4`, supervisor contract Test 9 (a)-(d) and the Test 2 reset amendment, in `test/test_sse_first_frame.rb`.
- **Tests: unit and release tests now run integration-test-data `v2026.10.16.4`.** It also moves the two `get_or_raise` init-timeout cases to `http://192.0.2.1:1` (qfg-goi1.6). The chaos workflows stay on `v2026.10.16.2`.
- **Fix (patch): `Client#stop` no longer leaks the SSE worker thread or waits 2 seconds (qfg-yrly).** Stopping a client with a live stream left the SSE worker blocked forever: the worker left the stream with a `break` inside `read_body`, and Net::HTTP then read the rest of the endless stream to finish the response. `stop` waited 2s for the worker and then returned with the thread still running, and the thread kept the old client alive in memory. The SDK also closes the stream when it enters auth-failed, so each auth-failed entry leaked one thread too. The worker now leaves the stream without that read, so `stop` returns promptly and the thread exits. Tests: `test/test_sse_close_during_stream.rb` (close during a live stream and during a blocked read), and the close assertion in `test/test_sse_config_client.rb` now checks the real worker thread.
- **Fix (patch): a config update is now applied to the store all at once (qfg-i86q).** The SDK wrote each config of a new envelope into the live store one key at a time, so a request evaluating during that write could see a flag from the new envelope with a segment from the old one, or a key that was briefly missing, and get the wrong value with no error or log. Each install (SSE, polling, the initial fetch and a datadir reload) now builds the new set of configs first and swaps it in with one write, like sdk-go, and each lookup reads one snapshot from start to finish (the flag, its segments and any `decryptWith` key). `ConfigStore` gains `replace_all`; `get`, `set`, `delete`, `keys` and `all_configs` behave as before. Test: `test/test_config_loader_atomic_install.rb` (a reader during 198 installs; before this fix about 40% of its reads were wrong).

## 1.8.0 - 2026-10-16

- **UPGRADE: retry cadence and log levels change after a rejected 401/403/404/410 fetch cycle; a revoked key logs one config ERROR. `terminal_failure?` changes meaning. Minor (1.8.0): one auth-failure rule across the SDKs (qfg-goi1.10.26). This reverses the qfg-i5xv latch.**
  - **No latch.** Before, the first SSE 401, 403 or 404 stopped the stream for the life of the client and kept the fallback poller off, so a key that was rejected once (or a transient primary 401) left the client on stale config until it was rebuilt. Now an auth-class stream response (401, 403, 404, and now 410) keeps the normal reconnect ladder, and the fallback poller engages on its usual schedule (at once if SSE never connected, 2x the poll interval after a mid-life drop).
  - **Auth-failed.** A poll cycle (the fallback poller's, or each poll with `enable_sse: false`) that gets no 200 or 304 on any leg and a 401/403/404/410 on the primary leg puts the client in auth-failed. Primary rejected + secondary 503 or timeout enters; primary 503 + secondary rejected does not. While auth-failed: no stream, no polling, one fetch probe across every leg every 150-300s (with `enable_sse: false`, the larger of that and the poll interval), with no doubling and no give-up. The first probe that gets a valid 200 or a 304 on any leg installs it, logs one INFO and resumes streaming (from its base backoff) and polling. `connection_state` is `:disconnected` while auth-failed, never `:falling_back`.
  - **Logging.** On entry: one ERROR, `config fetch rejected (HTTP <status> from <host:port>) ...`, naming the status and host, never the key, in place of that cycle's per-leg lines. Probes log at DEBUG. Before entry, an SSE 401/403/404/410 logs one WARN per status (re-armed by a 200) and DEBUG after that; before, a 401/403/404 logged one ERROR and a 410 logged two ERRORs per attempt. Other SSE errors (5xx) log as before.
  - **`terminal_failure?` now means "auth-failed right now".** It turns true when a poll cycle is rejected as above (about 120s after a mid-life stream drop, at once if SSE never connected), not on the first SSE 401, and it goes back to false when a probe is accepted. Code that rebuilt the client when it saw `true` can stop doing so; the client recovers by itself. Name, signature and return type are unchanged.
  - `SSEConfigClient::SSEHTTPTerminalError` and `TERMINAL_HTTP_CODES` are deprecated aliases of the new `SSEHTTPAuthError` and `AUTH_HTTP_CODES` (`[401, 403, 404, 410]`).
  - Tests: supervisor contract Test 8 (a)-(g) (integration-test-data `v2026.10.16`, already contained in the pinned `v2026.10.16.1`) in `test/test_supervisor_auth_failure.rb`, plus the repro8 regression (a revoked key on every leg: one poll cycle, then probes, then recovery).
- **UPGRADE: may change who matches a rule. Minor: one set of rule-operator semantics across the SDKs (qfg-goi1.5.7).** Pass dates to `PROP_BEFORE` / `PROP_AFTER` rules as epoch milliseconds (an Integer, a Float, or an all-digit string) or as an ISO 8601 / RFC3339 timestamp with `Z` or a numeric offset, such as `2025-01-01T00:00:00Z` or `2025-01-01T09:00:00+09:00`. Three changes:
  - **Dates are strict on both sides.** The context value and the rule's date are now read with one grammar: epoch ms, or RFC3339 with an uppercase `T` and a `Z` or `+hh:mm` / `-hh:mm` offset (fractional seconds allowed, truncated to ms). `DateTime.parse` is gone, so a date-only string (`"2020-01-01"`), an offset-less one (`"2020-01-01T00:00:00"`, which was read as UTC) and free-form text (`"Jan 1 2020"`) are not dates any more, and a rule comparing them does not match. Digit strings no longer accept `Integer()` extras such as `"0x10"` or `"1_000"`. A `Float::NAN` or `Float::INFINITY` context date no longer raises `FloatDomainError`; it does not match.
  - **Whole-number floats compare as plain digits.** In `PROP_IS_ONE_OF` / `PROP_IS_NOT_ONE_OF`, the starts-with / ends-with / contains operators and `HIERARCHICAL_MATCH`, a context value of `1.0`, `1234567.0` or `5e9` now reads as `"1"`, `"1234567"`, `"5000000000"` (it was `"1.0"`, `"1234567.0"`, `"5.0e9"`), so `is one of ["1234567"]` matches it and a list holding `"1.0"` no longer does. Non-integral floats (`1.5`) and Integers are unchanged; booleans still read `"true"` / `"false"`.
  - **Abbreviated versions.** `PROP_SEMVER_*` reads `"2"` as `2.0.0` and `"2.0"` / `"4.1"` as `2.0.0` / `4.1.0`, on the context and the rule side, so an app reporting `"4.1"` now matches a `4.1.0` rule. A prerelease or build suffix still needs the full `x.y.z`, and a `v` prefix is still not a version. `SemanticVersion.parse` itself stays strict.
  Matches integration-test-data `v2026.10.16.1` and the other SDKs.
  Approved as minors under Decision 1 (qfg-goi1.5, 2026-10-09).
- **UPGRADE: may change returned values. Minor: JSON values are returned as a fresh copy on every call (qfg-goi1.10.3).** `get`, `get_json` and `get_json_details` (also on `BoundClient`) used to return the SDK's own Hash or Array for a JSON config. If your code changed the result (for example added a key or appended to a list), every later read in the process saw the change. Each call now returns its own copy of the Hashes and Arrays, so changes stay local. What changes for you: two calls no longer return the same object (`equal?` is false; `==` is still true), and code that relied on mutating the result to change config no longer does. Values are not frozen, so code that mutates its own copy keeps working. Strings are not copied: `get_string` and the strings inside a JSON value are the same objects as before. Matches sdk-go, sdk-net and sdk-java.
- **CI: unit and release tests now run integration-test-data `v2026.10.16.1` (qfg-goi1.5.7).** It adds the OPERATOR EDGES cases (bool and digit-string one-of, int ranges, prerelease and abbreviated semver, strict dates). The chaos workflows stay on `v2026.10.03`.
- **Fix (patch): `EnvVarParseError` messages now use the cross-SDK wording (qfg-goi1.10.21).** An ENV_VAR value that cannot be converted to the config's type now raises with `environment variable "<NAME>" cannot be converted to <type> for config "<key>"` (for example `... cannot be converted to int for config "my.key"`), the template pinned by integration-test-data `v2026.10.12`. It was `Evaluating <key> couldn't coerce <NAME> to <type>`. A malformed stored duration reads `stored value cannot be converted to duration for config "<key>"`. The value is still never in the message. Only the message text changes; the exception class and when it is raised are unchanged.
- **CI: unit, contract and release tests now run integration-test-data `v2026.10.12` (qfg-goi1.10.21).** It adds the coercion-message cases above, confidential weighted-variant and ENV_VAR telemetry redaction cases, and an env-scoped decryption key case. The chaos workflows stay on `v2026.10.03`.
- **Docs: the README now says that the SDK adds the `qfg login` email to every evaluation as `quonfig-user.email` by default, and how to turn it off (`enable_quonfig_user_context: false` or `QUONFIG_DEV_CONTEXT=false`) (qfg-goi1.2.40).** No code change.
- **Fix (security, patch): a `confidential` or `decryptWith` variant inside a weighted rollout is now redacted in telemetry (qfg-goi1.2.39).** The evaluation-summary redaction looked only at the outer `weighted_values` wrapper, which is never flagged, so the selected variant went out as `selectedValue` in plaintext (for `decryptWith`, the decrypted secret). The selected variant is now sent as `*****<md5[0,5]>` over its stored value (the ciphertext for `decryptWith`), the same as a non-rollout secret and the same as sdk-go, sdk-node and sdk-java.
- **Fix (patch): `Client#stdlib_formatter` no longer raises out of the host app's `::Logger` calls (qfg-goi1.2.28).** `Client#get` raises on a resolution error (for example `MissingEnvVarError` when the log level is provided by an env var that is unset on this host, or `DecryptionError`) even when a default is passed, and the formatter let that escape, so every `logger.info` raised. The formatter now emits the line in that case, the same as `SemanticLoggerFilter` since 1.7.2. `Client#should_log?` itself is unchanged.
- **Fix (patch): example-context telemetry now copies the context when it is recorded (qfg-goi1.2.35).** The SDK kept the caller's nested Hashes and Arrays by reference and serialized them later on the telemetry thread, so changing them after `get` changed what was sent. A `Float::NAN` or `Float::INFINITY`, or a Hash or Array that contains itself, made the whole telemetry window fail to serialize, so that window's evaluation summaries, context shapes and example contexts were all lost. Now, at record time: nested Hashes and Arrays are copied (keys as strings, up to 32 levels deep), strings are copied, symbols become strings, NaN and Infinity become `null`, the edge that closes a cycle is left out, and any other object is sent as its `to_s`, as before (so a UUID-like key object still makes the example reportable). Only a value whose `to_s` raises is left out. Context shapes are unchanged. Evaluation is unchanged.
- **Tests: the datadir auto-reload burst test no longer sleeps between writes (qfg-goi1.2.29).** A 10ms sleep between five rewrites could outlast the 150ms debounce on a starved CI runner, so the test saw more than one reload (it failed once on Ruby 3.2 CI). The writes are now back to back, and a new filesystem-free test drives `DatadirWatcher` directly: events in one window fire once, a later event fires again, and `stop` cancels a pending fire. No library change.
- **Fix (patch): an install interrupted part-way through the store write is now repaired by the next delivery of the same envelope (qfg-goi1.10.2).** The SDK recorded the new config generation before it wrote the configs into the store, so an interrupt during the write (for example `Thread#raise` or `Timeout`) left a partly updated store marked as fully installed, and the same-generation redelivery that follows (SSE re-sends the current envelope on every connect) was ignored as a duplicate. The generation now advances only after the store write.
- **Fix (patch): the SSE line reader no longer rescans its whole buffer on every chunk (qfg-goi1.10.2).** A long SSE line (a large config envelope) delivered in small chunks cost O(n^2) time: 100,000 one-byte chunks took about 9 seconds. Scanning now resumes where the previous chunk stopped, and the consumed bytes are dropped once per chunk instead of once per line. Parsing results are unchanged; there is still no size cap.

## 1.7.2 - 2026-10-09

- **Fix (security): `TypeMismatchError` and `EnvVarParseError` messages no longer include the value (qfg-goi1.2.11).** Reading a `confidential` or `decryptWith` config through the wrong typed getter (for example `get_int` on a secret) put the decrypted plaintext into the exception message and into `*_details.error_message`, which end up in logs and error trackers. An unparseable ENV_VAR or a malformed stored duration put the raw value into `EnvVarParseError`. The messages now name the key, the expected type and the actual class (`TypeMismatchError`), or the key, the env var name (or `stored value`) and the target type (`EnvVarParseError`). The doubled word in `expected expected Integer` is fixed. Only the message text changes; the exception classes and when they are raised are unchanged.
- **Fix: datadir mode and the dev-context loader read their JSON files as UTF-8 whatever the process locale (qfg-goi1.2.11, qfg-xy92).** Under `LANG` unset or `LANG=C` (systemd units, cron, many minimal and distroless images) Ruby's default external encoding is US-ASCII, and any non-ASCII byte in a config file (for example an em dash in a `description`) or in `quonfig.json` made `Client.new` raise `Encoding::InvalidByteSequenceError`, so the app could not boot in datadir mode. The same applied to a non-ASCII email in `~/.quonfig/tokens.json`. These files are now always read as UTF-8.
- **Fix: `SemanticLoggerFilter` no longer raises out of the host app's log calls (qfg-goi1.2.11).** `Client#get` raises on a resolution error (for example `MissingEnvVarError` when the log level is provided by an env var that is unset on this host, or `DecryptionError`) even when a default is passed, and the filter let that escape, so every log call through SemanticLogger raised. The filter now treats any such error like a missing key: it returns `true` and SemanticLogger's own static level decides.
- **Docs: the README typed-getter section now matches the code (qfg-goi1.2.11).** It documented `get_string(key, contexts = nil)`, said a missing key or a type mismatch returns `nil`, and said `get_duration` returns `Float` seconds; the examples passed the context as `user: {...}`, which raises `ArgumentError: unknown keyword: :user`. The getters are `get_*(key, default:, context:)`; a missing key returns `default:` or follows `on_no_default` (`:raise` by default); a type mismatch raises `TypeMismatchError`; `get_duration` returns integer milliseconds. No code change.
- **Fix: concurrent `Quonfig.init` calls build one client (qfg-goi1.2.11).** The "already initialized" check ran outside the write lock, so two threads calling `Quonfig.init` at the same time could each build a `Client`, leaving one orphaned with a live SSE stream and telemetry thread that nothing stopped. The check is now repeated inside the lock; the second caller gets the existing client and the usual "already initialized" warning.
- **Tests: pin `minitest` below 6 in the Gemfile (qfg-goi1.2.11).** A fresh resolve without `Gemfile.lock` picked minitest 6.0.6, which drops `minitest/mock`, and the suite failed to load. The committed lock already held 5.27.0, so CI was unaffected. No library change.
- **Fix: `PROP_MATCHES` / `PROP_DOES_NOT_MATCH` regexes have a 0.1s match timeout on Ruby 3.2+ (qfg-goi1.2.11).** A pattern that backtracks catastrophically (backreferences and lookarounds defeat Ruby 3.2's regex memoization) could pin the evaluating thread for seconds to hours. On Ruby 3.2+ the match now stops after 0.1s and the criterion does not match, the same as an invalid regex. Ruby 3.0 and 3.1 have no regex timeout and are unchanged.
- **Chaos: `server_metric(...)` expectations are now reported as SKIPPED with a reason instead of silently evaluating to 0 and passing (qfg-goi1.1.3).** api-delivery exports its metrics only by OTLP push, so the rig has nothing to scrape; server-side lag is covered by the staging drill (qfg-47c2.19) and the `QuonfigSubscriberLagHigh` alert. Each skipped expectation prints a `SKIP` line with the reason, the scenario summary counts skips separately, and the run ends with a tally of every skipped expression. In a compound expression the skipped leaf is neutral: the other leaves are still enforced (scenario 02 still requires `connected`). No library change.
- **Chaos: an unknown `client.sdkMetric(...)` name now fails the expectation with `unknown sdkMetric "<name>"` instead of silently evaluating to 0 (qfg-goi1.2.21).** The chaos probe returned 0 for any metric it did not implement, so a typo such as `client.sdkMetric('typo_total') == 0` passed without checking anything. The probe now reports the name as unknown and the evaluator fails loudly, matching sdk-go. Every metric name used by integration-test-data `v2026.10.03` is implemented, so no current result changes. No library change.
- **CI: the Chaos and Failover Chaos workflows now run integration-test-data `v2026.10.03`, the same tag as the unit and contract tests (qfg-goi1.1.3).** They were on `v2026.05.13` and `v2026.06.19.1`. The new tag adds the continuous freshness hold on scenario 05-sse-down (qfg-e3ja). Both workflows still build api-delivery from `main` on purpose (they exist to catch api-delivery drift) and now write the resolved api-delivery SHA to the run summary. No library change.

## 1.7.1 - 2026-10-03

- **Behaviour change (bug fix): weighted rollouts now hash non-ASCII text the same way as every other Quonfig SDK (qfg-1mvb).** The MurmurHash3 used to pick a weighted variant counted characters instead of UTF-8 bytes, so a config key or hash value containing non-ASCII text (for example `josé`, `日本語`, `🚀`) hashed to a different number than sdk-java, sdk-python, sdk-go and sdk-node. It now hashes the UTF-8 bytes. Ruby users whose hash value (or the flag's key) contains non-ASCII characters may move to a different variant on upgrade; afterwards they get the same variant as in the other SDKs. ASCII-only values and keys are unchanged.
- **Fix: `Quonfig::Reason.compute` now returns `:SPLIT` for weighted bucket 0 (qfg-mn8f).** It returned `:SPLIT` only for buckets 1 and up, so bucket 0 was reported as `:DEFAULT`/`:RULE_MATCH`. The SDK's own evaluation path does not use this method and already reported bucket 0 as `SPLIT`; this only affects code that calls `Quonfig::Reason.compute` directly.

## 1.7.0 - 2026-10-02

- **New: public `Client#get_or_raise` and `Client#get_duration_details` (also on `BoundClient`) (qfg-2agi.27).** `get_or_raise(key, default:, context:)` returns the value like `get`; a missing key with no `default:` raises `MissingDefaultError` even under `on_no_default: :return_nil`, and an unset ENV_VAR (`MissingEnvVarError`), an uncoercible ENV_VAR or malformed stored duration (`EnvVarParseError`) or a decryption failure (`DecryptionError`) raises. `get_duration_details` returns integer milliseconds in `EvaluationDetails`; a non-duration config is `ERROR`/`TYPE_MISMATCH` and a malformed value is `ERROR` with a nil value. The shared integration suite's init-timeout `get_or_raise` case now calls the public method instead of falling back to `get`.
- **Fix: durations follow the one grammar all Quonfig SDKs share, and a malformed duration returns the default instead of a made-up number (qfg-2agi.10).** Grammar (integration-test-data `tests/duration/grammar.yaml`): `P[nD][T[nH][nM][n[.fff]S]]`, at least one component, a fraction only on seconds (at most 9 digits), at most `P36500D`. Before, the pattern was unanchored, so `xxPT5Sxx` read as 5000 ms, `PT5M3H` as 300000 ms and `garbage` as 0. Milliseconds are now rounded half up on both the stored and the ENV_VAR path (`PT1.9999S` from an env var was 1999, now 2000).
  - `get_duration` on a malformed value (stored or ENV_VAR) returns `default:` and logs one warning per key. With no default it returns `nil` under `on_no_default: :return_nil` and raises `Quonfig::Errors::EnvVarParseError` under the default `:raise` policy.
  - `get_duration` on a config whose value type is not duration now raises `TypeMismatchError`, like `get_int` on a string config. Before, an int config's number was returned as milliseconds.
  - `get` on a malformed stored duration returns `nil` (was `0` or a wrong number).
  - `Quonfig::Duration.parse` raises `ArgumentError` on an invalid string (it returned `0`). New `Quonfig::Duration.parse_millis` (Integer ms or `nil`) and `Quonfig::Duration.valid?`. Values that used fractions on D/H/M (`PT0.5H`, `PT1.5M`) are now invalid; write `PT30M`, `PT90S`.
- **Fix: `Client#get` on a duration provided by an ENV_VAR now returns integer milliseconds, the same as a stored duration (qfg-2agi.22).** Before, it returned the raw ISO string (`PT30M` came back as `"PT30M"` from the env var but `1800000` when stored). `get_duration` was already correct.
- **Behaviour change (bug fix): a named context from a newer tier now replaces the whole same-named context from an older tier, instead of being merged into it property by property (qfg-2agi.36).** Tiers, oldest to newest: `global_context`, `with_context` / `in_context` scopes (outer to inner), per-call context. Example: with `global_context: { user: { 'role' => 'admin' } }`, a call passing `user: { 'plan' => 'pro' }` now evaluates with `user.plan` only; `user.role` is no longer present. Named contexts the newer tier does not mention (for example `team`) are still kept. A symbol name and a string name (`:user` vs `'user'`) count as the same named context. This is the documented rule. Callers that relied on the old property-level merge should pass every attribute of a named context they set.
- **Fix (security): evaluation-summary telemetry no longer sends the plaintext of `confidential` or `decryptWith` config values (qfg-2agi.15).** `selectedValue` now carries the `*****<hash>` redacted form the resolver already computed; before, `Client#get` reported the decrypted value. Non-confidential values are reported unchanged.
- **Tests: the shared integration suite now drives every case through the public `Quonfig::Client` (qfg-2agi.33).** Each case uses a datadir client and the typed getter named by its `type:` (`get_string`, `get_int`, `get_float`, `get_bool`, `get_string_list`, `get_json`, `get_duration`), `enabled?` or `get_or_raise`. Context tiers go through `global_context:`, `with_context` and `in_context`. Telemetry cases flush the client's real reporter to a local HTTP server and check the POST. Before, most cases called the internal resolver, and the harness redacted telemetry values itself, so a broken typed getter, a negated `enabled?` or dropped redaction left the suite green. No library change.
- **Tests: the shared integration suite now checks every duration case through the public `Client#get_duration`, with an exact integer millisecond comparison (qfg-2agi.4).** Before, it checked the internal resolver, so a bug in `get_duration` could not fail the suite. No library change.

## 1.6.0 - 2026-09-28

- **Change: a weighted rollout that hashes on a property missing from the context now hashes an empty value, so every such caller gets the same variant for that flag (qfg-9dxb.8).** Before, such evaluations got a random variant on every call. It is the same variant a context with the property set to `""` gets, and a variant with weight 0 is not served. The reason is still `SPLIT`. The `flag_metadata` of `get_*_details` results includes `'hashPropertyMissing' => true` when the property is missing, and the SDK logs one warning per flag. A weighted rollout with no hash property configured still picks a random variant on every evaluation, unchanged. Users whose context has the property keep the same variant as in 1.5.0.
- **Change: once the client holds a numbered config generation, a payload with generation 0 is ignored and the client keeps its current config (qfg-9dxb.9).** Only a delivery server with a damaged git store sends one. In 1.5.0 such a payload installed and could move the client back to older config. `held_generation` never goes backward. A client that has never received a real generation (for example one talking to `qfg serve`) still installs every payload.
- **Fix: a segment or `decryptWith` key that references itself (directly or through a chain) no longer crashes with `SystemStackError` (qfg-9dxb.7).** The looping segment reference evaluates as a missing segment. A `decryptWith` loop raises `DecryptionError`.
- **Fix: an HTTP 200 or SSE event that is not a config payload (for example `{}` from a proxy) is ignored instead of deleting all configs (qfg-9dxb.3).** Over HTTP the SDK tries the next server.

## 1.5.0 - 2026-09-25

- **Telemetry transport policy (qfg-y8je.8).** The telemetry POST had no timeout of its own (Faraday's defaults, 60s connect + 60s read); it now has a 15s overall deadline (`telemetry_timeout_ms`) and a 5s connect + TLS deadline (`telemetry_connect_timeout_ms`). A failed batch is kept byte-for-byte and resent (never merged with newer data, so the server dedups a resend of a batch that did land). Resends happen no sooner than 30s after a failure and honor `Retry-After` up to 10 min. The retained queue is capped at 5 batches / 2MB / 5 min (oldest dropped). At most one POST is in flight. 401/403/404 disable telemetry for the process with one ERROR; any other 4xx drops that batch with one ERROR. Before this, a failed batch was simply lost.
- **Oversize batches are dropped on failure.** A single batch larger than the 2MB byte cap (`telemetry_max_retained_bytes`) is POSTed once and, if that POST fails, dropped rather than kept; the drop counts toward the warning below. This fires for Ruby in practice: in a 24h production sample, sdk-ruby was the only SDK sending large batches (p95 874KB, p99 1.73MB, max 5.2MB, all example-context data) and 0.07% of its POSTs were over 2MB. Most of that size came from the old interval (next item), which let a window grow for up to 10 minutes; at 60s batches should be much smaller. To keep batches small regardless, use `context_upload_mode: :shapes_only` or a lower `context_max_size`.
- **Flush interval is a fixed 60s (`collect_sync_interval`, now explicitly defaulted).** The old default started at 8s and grew by 1.5x on every tick, including successful ones (a bug), reaching the 600s ceiling about 23 minutes after start; the exponential backoff is gone.
- **Logging (was a WARN on every failed POST):** a failed POST logs at debug; one WARN when data is actually dropped (then a summary at most every 10 min while drops continue); one INFO on recovery.
- **Shutdown:** `Client#stop` and the reporter's `at_exit` hook send the live window once with a 5s deadline and do not resend kept batches; an in-flight POST is abandoned. Exit is never blocked longer than that.
- **Memory caps:** the evaluation-summary, context-shape and example-context caps drop from 100,000 to 10,000 per window (`collect_max_evaluation_summaries`, `context_max_size`), the uniform server-SDK cap. The example-context once-per-hour rate-limit map is bounded at 100,000 keys. A summary key already seen keeps counting at the cap.
- **New options:** `telemetry_timeout_ms`, `telemetry_connect_timeout_ms`, `telemetry_max_retained_batches`, `telemetry_max_retained_bytes`, `telemetry_max_retained_age_ms`. Invalid values (non-numeric or <= 0) fall back to the default.
- Internal classes: `Quonfig::HttpConnection` gains `open_timeout_ms:` and sends a String body verbatim. `Quonfig::Telemetry::TelemetryReporter` gains `.build`, `tick`, `flush`, `close` and `debug_state`; `sync` and `stop` remain as aliases of `flush` and `close`. New `Quonfig::Telemetry::TransportQueue`.
- `context_upload_mode` default is unchanged (`:periodic_example`). No wire change, no removed public API, no new dependencies. Fork safety is unchanged: a forked child still builds its own reporter (and its own retained queue) on first use and never sends the parent's data.

## 1.4.1 - 2026-09-11

- **Fix (fork/telemetry): a forked child now reports under its OWN `instanceHash` (qfg-xcym).** `@instance_hash` was minted once in `Client#initialize` and survived `fork(2)`, so every forked child POSTed its telemetry under the **parent's** hash. The Quonfig Debugger groups SDK last-seen by that hash, so an 8-worker Puma cluster (or a `parallel`-gem batch) collapsed into a single instance row with the parent's and the children's windows interleaved on top of each other. A child now mints a fresh hash as part of the same post-fork rebuild that gives it fresh aggregators and a fresh reporter — before the reporter is constructed, so the hash the child POSTs under is its own. This is parity with Reforge, where a forked process simply builds a whole new client. The parent's hash is never touched, and a child's row count is unchanged (it already reported its own window; it just did so under the wrong identity). Present since 0.0.16.
- **Fix (telemetry): only a STRICTLY older payload counts as `guardRejected` (qfg-rr5b).** The reject-older install guard treated an **equal**-generation payload as "older" and counted it, but two server behaviors re-deliver the envelope a client already holds in perfectly normal steady state: api-delivery's SSE `sendInitialConfig` re-sends the current envelope on every connect regardless of the `Last-Event-Id` the client sends, and a config poll against an empty per-leg ETag slot — a fresh transport, a reconnect, the fallback poller's engage fetch — answers with a full 200 at the same generation. A healthy client therefore reported `guardRejected >= 1` from initialization alone and picked up another on every SSE reconnect, which is noise in a field whose entire purpose is to say "a leg tried to move us **backwards**". **Semantic narrowing worth noting if you query this field: equal-generation re-deliveries are no longer counted, so `guardRejected` will read lower than on 1.4.0 for the same traffic — that is the fix, not a regression.** Nothing else about the guard changed: an equal-generation envelope is still not installed, still returns `:not_modified`, and still advances the liveness stamp exactly where it did before, and the unversioned (`generation <= 0`) carve-out is untouched. No wire, ClickHouse, or dashboard-query change is required. This is the Ruby half of a change being applied across all six backend SDKs (sdk-python ships it in 1.4.1; Go, Java, .NET and Node follow in their next releases), so counts may differ across languages until then.
- **Docs (fork): a child forked from inside an `on_update` callback must exit (qfg-ec2q).** `on_update` runs on the SDK's SSE reader thread, so a child created with non-block `fork` (no block) from inside that callback inherits that thread as its one surviving thread. If the child does its work and *returns* from the callback instead of exiting, the inherited reader resumes its read loop on the **parent's** socket and consumes frames the parent never sees. The README fork section now says to `exit!` (or `exec`) from such a child. Block-form `fork { ... }`, any child that exits, the documented patterns, and the `parallel` gem are all unaffected — no code change.

## 1.4.0 - 2026-09-10

> **If you fork worker processes and keep evaluating in the parent, upgrade.** On 1.0.0–1.3.0 the parent process went permanently dark after any `fork(2)` — it kept serving whatever config snapshot it held at the moment of the fork, forever, while `connection_state` reported `:connected`.

- **Fix (fork): the `Process._fork` hook is now child-only — the parent is never touched (qfg-lv4n.1).** Since 0.0.16 the hook tore the SSE worker, fallback poller, telemetry reporter, and datadir watcher down **in the parent** before the fork syscall, and restarted them only in the child. Any topology where the parent keeps evaluating after a fork — a Sidekiq process using the `parallel` gem, a `fork { ... }` inside a job, a rake task that forks — lost live updates permanently. A customer's Sidekiq process served a 13-day-old snapshot through four rollout changes this way. The hook now does **nothing** on the parent side: the parent keeps its stream, its poller, its telemetry reporter, and its live config straight through any number of forks. This restores the design every other SDK in this space uses (Reforge's `Reforge.fork`, LaunchDarkly's `postfork`, dd-trace-rb / redis-client / connection_pool, which all branch on the child stage of `_fork` only). No customer wiring is required, and no public API was removed.
- **Change (fork): a forked child re-initializes on its FIRST use of the client, and never inherits the parent's config snapshot.** The hook does no I/O at all: it drops what the child inherited — including the parent's store — and arms a flag. The first `get` / `defined?` / `keys` / details lookup in the child then does exactly what `Client.new` does: its own blocking config fetch under the configured `init_timeout_ms` and `on_init_failure`, then its own SSE stream (or fallback poller) and its own telemetry reporter. Three consequences worth knowing: the first call in a forked child pays one fetch; a child that never uses the client costs nothing (no fetch, no socket, no thread, and `stop` returns immediately); and because the child's store starts empty, its first envelope is *installed* rather than dropped by the reject-older guard as same-generation. This is full parity with Reforge, where a forked process simply builds a new client. `connection_state` does not trigger the re-initialization — a diagnostic must never open a socket — and answers `:initializing` while one is pending.
- **Fix (fork): concurrent first use in a child waits for the one rebuild (qfg-lv4n.1).** The re-initialization used an unlocked fast path and cleared its pending flag *before* doing the work, so only the thread that won the mutex actually blocked: every other thread read the cleared flag, skipped the mutex, and evaluated against the brand-new **empty** store. Sixteen threads hitting a freshly forked client against a 400ms config endpoint returned `{nil=>15, "v1"=>1}`. The flag now stays set for the whole rebuild, so every other caller blocks on it and then sees the fetched config — one fetch, one stream dial, one reporter per child, however many threads race the first request. A same-thread guard keeps a customer logger (a `semantic_logger_filter` / `stdlib_formatter` that evaluates a config) from deadlocking on the non-reentrant lock if it fires from inside the rebuild.
- **Fix (fork): a hard timeout mid-rebuild no longer leaves the child dark forever (qfg-lv4n.1).** `Timeout::ExitException` (Ruby 3.3's `timeout` 0.4.1), rack-timeout's `RequestTimeoutException`, and `Thread#kill` are all `Exception`, not `StandardError`, so they crossed the rebuild's rescue untouched — and with the pending flag already cleared, every later call in that child returned `nil` over an empty store with no stream, no poller and no reporter, permanently. The flag is now cleared at the point the child actually has a live path to config, so anything that escapes before that leaves the rebuild armed and the next call retries it.
- **Fix (fork): `stop` racing an in-flight rebuild no longer orphans an SSE worker (qfg-lv4n.1).** `stop` cleared the pending flag and tore down without taking the rebuild lock, so a rebuild already past that point went on to build a stream nothing held a reference to and nothing could close. `stop` now raises its stopped flag **before** queueing for the rebuild lock — an in-flight rebuild sees it and starts neither an update channel nor a telemetry reporter — and the teardown itself runs under that lock, so it can never interleave with construction.
- **Fix (fork): a datadir child whose rebuild fails no longer dials SSE (qfg-lv4n.1).** The failure path started the update channel regardless of mode, so a child of a purely **offline** (datadir) client opened a stream to `stream.primary.quonfig.com` on its first lookup and then logged ``Error applying SSE envelope: undefined method `apply_envelope' for nil`` for every envelope that arrived — with nothing re-armed, repairing the workspace on disk never helped. A datadir client's healing path is the filesystem: the failure path now starts the datadir watcher when `data_dir_auto_reload` is on, and otherwise re-arms the rebuild so the next use retries the load.
- **Fix (fork): `after_fork_in_child` called in the PARENT is now a no-op (qfg-lv4n.1).** Releases 1.0.0–1.3.0 documented calling `Quonfig.instance.after_fork_in_child` in the parent after `fork` returned as the workaround for the parent going dark. On 1.4.0 the parent's components are alive, so each such call orphaned a live SSE worker and its stream, zeroed the store, and stopped the **owner's** telemetry reporter — three calls took a process from 2 worker threads and 1 live stream to 8 and 4, and the orphans outlived `stop`. The hook now early-returns (one debug line) in the process that **owns** the client, decided by comparing the current pid against the one stamped when the client was built. **If you added that call in the parent as a 1.3.0 workaround, remove it; it does nothing there now.**
- **Fix (fork): a child forked from inside an `on_update` callback rebuilds like any other child (qfg-lv4n.1).** Parent-vs-child detection asked whether the inherited SSE worker thread was alive. `on_update` runs *on* that worker thread, so a customer who forks from the callback forks on it — making it the child's one surviving thread, and making the inherited `@worker.alive?` answer **true in a real child**. Such a child was classified as the parent: the hook ignored it, it served the parent's snapshot for the rest of its life, reported `:connected`, and resumed the parent's SSE loop on the shared file descriptor. Ownership is now a pid stamp taken at construction (and re-taken when a child rebuilds), so a pid mismatch is proof of a fork child whatever the inherited `Thread` objects claim. The same stamp closes the other end of the hole: a parent-side `after_fork_in_child` on a client with no threads at all (datadir + `data_dir_auto_reload: false` + no SDK key) sailed straight past the old liveness guard and wiped the live store; it is now correctly a no-op.
- **Fix (fork): a retried rebuild no longer dials a second stream (qfg-lv4n.1).** The rebuild disarms its pending flag only *after* the update channel is up, so a non-`StandardError` landing in that window (rack-timeout, `Timeout::ExitException`, `Thread#kill`) left the flag armed **with a live stream**. The retry re-ran network init, opened a second SSE stream, and overwrote `@sse_client` — orphaning the first worker where `stop` could never reach it, and leaving the child holding two streams against the delivery service. `start_update_channel` is now idempotent: it returns immediately if an SSE worker or poll supervisor is already alive.
- **Fix (fork): `on_init_failure: :raise` behaves the same in a forked child as in a fresh client (qfg-lv4n.1).** A failed re-initialization was always swallowed and logged, so the documented "exactly like a newly constructed client" was false for the one option whose entire job is raise-vs-return. Under `:raise` the first use in a child now raises the init error out of the lookup — Reforge does the same, raising the init error out of `get` itself — and later lookups keep raising, without re-fetching, until the update channel lands an envelope. The update channel is still started on the way out so the child can heal. **Note that `:raise` is the default**, so with default options a forked child whose first lookup lands in a total delivery outage (primary and secondary both unreachable) raises where 1.3.0 silently served the parent's snapshot; set `on_init_failure: :return` if you would rather a child serve defaults through an outage. `:return` is unchanged: one line logged, defaults served.
- **Fix (fork): `Quonfig.fork` / `Client#fork` in a child the hook already prepared returns the same client (qfg-4t5o).** The 1.0–1.3 README taught `on_worker_boot { Quonfig.fork }`, and on Ruby 3.1+ that call ran *after* the `Process._fork` hook had already prepared the client in the worker. Before first use it discarded the prepared client and built a second one with an eager fetch; after first use it left the worker holding two live SSE streams and two telemetry reporters, the first pair orphaned where `stop` could never reach them. `Client#fork` now returns `self` when the hook has already prepared it in the current process, so a leftover call from older docs is harmless. Outside a hook-prepared child (the owning process, Ruby 3.0, a client stopped before the fork) it still builds a fresh client, which is the Ruby 3.0 manual-wiring path; the old client is never stopped.
- **Fix (fork): the public `store` / `resolver` / `evaluator` / `config_loader` readers route through the post-fork re-initialization (qfg-lv4n.1).** They bypassed it entirely, so in a forked child that had not been used yet `client.store.get(key)` answered `nil` and `client.resolver.get(key, {})` raised `MissingDefaultError` against the empty store. They stay public (semver) and now re-initialize before handing the component back; reading one in a forked child can therefore block on the child's own fetch.
- **Fix (fork): the child drops inherited references instead of closing them.** `fork(2)` duplicates file descriptors, so the child's copy of the SSE socket points at the connection the **parent** is still streaming on — closing it would write a TLS `close_notify` onto that shared connection and kill the parent's stream. The child now nils `@sse_client`, `@poll_supervisor`, `@telemetry_reporter`, `@datadir_watcher`, and the pending fallback-engage timer without calling `close` / `stop` / `join` on any of them (joining an inherited thread blocks forever, since the thread does not exist in the child), then builds everything fresh.
- **Fix (fork): the child's telemetry starts empty.** The forked child gets brand-new context-shape, example-context, evaluation-summary, and failover aggregators rather than inheriting the parent's half-full ones (the reporter is not *started* until the child's first use). The parent flushes the data it collected; the child reports only its own, so a fork no longer double-counts a window of evaluations.
- **Fix (fork/telemetry): the inherited `at_exit` drain no longer speaks for the parent.** `TelemetryReporter#start` registers a process-wide `Kernel.at_exit` closure over the reporter; `fork(2)` copies it, and dropping the client's reference in the child does not unregister it — so any child that exited the normal way (block-form `fork` + `exit`, which is what the `parallel` gem does) POSTed a full copy of the **parent's** un-flushed window under the parent's `instanceHash`, and the parent then POSTed it again. The reporter now records an owner pid on `start`, and `sync`, `stop`, and the `at_exit` drain are no-ops (one debug line) in any other process; the child additionally discards the inherited aggregators. Measured on a three-child `Parallel.map`: 404 evaluations reported for 101 performed, now 101. Nothing is closed, stopped, or joined — the thread does not exist in the child and the HTTP connection's fd is shared with the parent.
- **Fix (fork): one client failing to rebuild no longer takes the rest of the registry down with it.** The child-side fan-out was covered by a single hook-wide rescue, so the first `after_fork_in_child` to raise (thread exhaustion, a customer logger that raises) aborted the loop and every client behind it in the registry stayed dark. Each instance now has its own rescue and the fan-out continues, logging the failure at error.
- **Fix (fork): a forked datadir child gets its own telemetry reporter (qfg-vquv).** The datadir branch of `after_fork_in_child` returned before the aggregator/reporter rebuild, so a datadir + SDK-key child — an emitting combination since 1.3.0 — recorded nothing of its own for the rest of its life. It now rebuilds aggregators and reporter under exactly the SDK-key gating a fresh client applies.
- **Fix (diagnostics): `connection_state` derives from liveness, not from a stored flag.** It previously answered `:connected` off `@sse_state` alone, which the teardown path never reset — so a client with no SSE worker and no poller alive still reported healthy. That is why the incident above stayed invisible for 13 days. A network client that is supposed to hold an SSE stream and has no live worker now reports `:disconnected`. The documented value set (`:initializing`, `:connected`, `:disconnected`, `:falling_back`) is unchanged, and `:connected` still covers datadir mode and post-fetch clients with SSE disabled.
- **Deprecated: `Client#before_fork_in_parent`.** Still public and still works, but the fork hook no longer calls it. There is no longer any reason to tear a parent down before forking; call `stop` if you want a client dead. Slated for removal in 2.0.0.
- **Docs:** "one telemetry POST at exit" for a per-job forking worker is now qualified — the at-exit drain only happens when the child exits *normally*. `Parallel` children do; **Resque children call `exit!` by default**, which skips every `at_exit` handler, so there is no drain and no telemetry POST unless `RUN_AT_EXIT_HOOKS=1` is set.
- **Docs:** the README's fork section previously claimed the SDK covered "Sidekiq's parent-forks-workers model" (Sidekiq OSS does not fork — it runs jobs on threads) and documented "does not auto-restart the parent" as intentional. Both are corrected. The Puma snippet no longer suggests `before_fork { Quonfig.instance.stop }`, and the cases that actually fork inside Sidekiq (the `parallel` gem, an explicit `fork { }`, Enterprise swarm) are named as covered. The Ruby 3.0 `parallel` snippet no longer calls `Quonfig.fork` once per row (that builds a client per item; it is now a pid-memoized rebuild once per child process, with a note that 3.0 is EOL), and the Puma/Unicorn worker-boot snippets show `SemanticLogger.reopen` alone on 3.1+ — calling `Quonfig.fork` there after the hook has already rebuilt leaves the worker with two live SSE streams and two reporters.

## 1.3.0 - 2026-08-18

> **Heads up — datadir users will start emitting telemetry.** Datadir mode with a valid SDK key now emits usage telemetry as documented; it previously sent nothing. If you run the SDK with a `datadir:` (or `QUONFIG_DIR`) **and** an SDK key, upgrading to 1.3.0 means evaluation summaries and context telemetry begin flowing to the telemetry service from that deployment — data you were not sending on 1.2.0. Disable with the standard telemetry options if unwanted (`collect_evaluation_summaries: false` and `context_upload_mode: :none`). A datadir client with **no** SDK key still sends nothing at all.

- **Fix (telemetry): the telemetry gate is SDK-key presence, not delivery mode (qfg-5x9x).** `Options#telemetry_allowed?` consulted `local_only?` (i.e. "is a datadir set?"), which forced every `collect_max_*` to `0` the moment a datadir was configured. With no collector limits the client built no aggregators, took `initialize_telemetry`'s early return, and never constructed a `TelemetryReporter` — so a datadir client holding a perfectly valid SDK key emitted **no** evaluation summaries, **no** context telemetry, nothing at all. Datadir is a config-**delivery** mode: it decides where config comes from, not whether usage is reported. The gate is now the SDK key alone, which is what identifies the workspace telemetry is attributed to. This aligns sdk-ruby with sdk-node, sdk-go, sdk-python, sdk-java, and sdk-net, and is the inverse of the defect fixed for sdk-go / sdk-python in 1.2.1 (those *over*-sent without a key). No wire-format change, no new dependencies, no public API removed.
- **Fix (telemetry): a keyless client now collects nothing at all.** Without an SDK key there is no workspace to attribute telemetry to, so the aggregators are no longer even allocated and the reporter never starts (previously the collectors filled up in delivery mode and were discarded at flush time). Behavior for the open-source / no-account path is unchanged from the outside — still zero telemetry HTTP — but nothing is accumulated in memory on the way there.
- **Deprecated: `allow_telemetry_in_local_mode:` is now a no-op.** It existed only to re-enable telemetry that datadir mode had suppressed; with mode out of the decision there is nothing left for it to unlock. The kwarg is still accepted so existing callers keep working, and it can neither enable telemetry without a key nor suppress it with one. Slated for removal in 2.0.0 — use `collect_evaluation_summaries: false` / `context_upload_mode: :none` to opt out.
- **Docs:** the README's datadir section previously claimed the mode "performs no network I/O" unconditionally. It now states the delivery-side guarantee precisely (no config fetch, no SSE, no polling) and documents the telemetry gate, including how to run datadir + key with telemetry off.

## 1.2.0 - 2026-07-08

- **Feat (options): warn when an explicit `api_urls` disables automatic failover (qfg-41nh.26).** The default (and every `QUONFIG_DOMAIN`-derived) `api_urls` list carries a primary AND a secondary leg, and the HTTP config-fetch hedges/fails over between them (the secondary runs on separate infrastructure). An explicit `api_urls:` replaces that list wholesale, so a single-entry override silently dropped the secondary and disabled automatic failover. The client now logs one WARN at init when the caller explicitly set `api_urls` and the resolved list has fewer than two legs, pointing at the fix (pass both a primary and a secondary URL). Behavior is otherwise unchanged; no new dependencies. A new README "Failover & `QUONFIG_DOMAIN`" section documents the URL derivation and the failover model.
- **Feat (telemetry): emit failover-behavior signals on the existing telemetry wire (qfg-41nh.18).** The SDK now folds three additive failover counters into the periodic telemetry flush so the failover dashboards can be built — previously no SDK emitted any failover signal. Each flush window that saw failover activity ships one `failover` event alongside the existing `summaries` / `contextShapes` / `exampleContexts` events: `hedgeFired` (config-fetch cycles where the parallel primary+secondary hedge fired its secondary leg), `guardRejected` (installs dropped by the reject-older ordering guard, counted on BOTH the HTTP config-fetch path and the SSE message path), and `resolvedFromPrimary` / `resolvedFromSecondary` (which upstream leg served each successful HTTP install; SSE/datadir installs are not counted). `resolvedFromLkg` is reserved and always `0`. The event is emitted only when at least one counter is non-zero in the window, so a steady-state client with no config churn emits nothing. Recording rides the existing telemetry opt-out (nothing is emitted unless telemetry is enabled) and adds only a per-config-refresh mutex increment — no new dependencies, no per-evaluation overhead. Wire shape is additive and matches sdk-go exactly (an older api-telemetry strips the unknown field).

## 1.1.1 - 2026-07-03

- **Fix (SSE): the stream leg is pinned to the primary stream URL — SSE never fails over (qfg-41nh.6).** The reconnect loop previously rotated through `sse_api_urls` on every reconnect, so with the default two derived stream URLs a primary blip silently parked the live stream on `stream.secondary` and bound config freshness to the mirror. The stream now always dials `sse_api_urls[0]` and retries it forever with backoff (matching sdk-go); failover remains HTTP-poll only, and the HTTP config-fetch hedge still uses both `api_urls` legs. The `sse_failed_over_to_secondary?` diagnostic is now latched at the dial site, and the failover chaos harness hands the client both stream legs so the f05 probe actually exercises the pin.
- **Fix (delivery): per-leg config-fetch aborts are now wall-clock (qfg-41nh.6).** The per-leg timeout was enforced with Faraday/Net::HTTP phase timeouts, which are per-read — a slow-drip upstream (one byte per interval) could hold a "bounded" leg open indefinitely and wedge the init fetch, a fallback poll tick, or the hedge drain. `timeout_ms` (plus a small headroom) is now also enforced as a wall-clock ceiling over the whole request, surfacing a `Faraday::TimeoutError` through the existing failure paths. Hedged legs additionally always settle their drain slot, so `fetch!` is guaranteed to return within the per-leg abort budget.
- **Fix (client): liveness signals no longer lie during outages (qfg-41nh.6).** The fallback poll worker stamped `last_successful_refresh` and fired `on_update` on every tick regardless of fetch outcome, so a total outage with `on_init_failure: :return` reported `ready? == true` over an empty store. The worker now stamps freshness only on successful fetches (`:updated` / `:not_modified`; a 304 or guard-rejected-but-successful response counts) and fires `on_update` only when an envelope is actually installed, matching sdk-go.
- **Fix (client): the fallback poller fetches immediately on engage and logs the engage edge (qfg-41nh.6).** The poll worker previously slept a full interval before its first fetch, so the first post-engage data arrived ~180s after SSE loss (default 60s interval) vs ~120s in sdk-go; it now fetches first, then sleeps. Engaging Layer 2 also logs at WARN (previously silent — only the stop path logged, at debug), matching sdk-go's operator signal.

## 1.1.0 - 2026-07-01

- **Feat (delivery): the HTTP config-fetch is now a parallel-failover hedge (qfg-7h5d.1.14).** On every init/refresh config fetch the SDK fires the **primary** `api_urls` leg first; if it answers within `config_fetch_hedge_delay_ms` it **wins and the secondary is never contacted** (cold standby — a healthy system adds zero secondary load). If the primary is slow past the hedge delay **or** errors fast, the SDK **also** fires the secondary **in parallel** without cancelling the primary. Whatever arrives is installed through the existing reject-older guard, so watermark-max falls out for free: the higher generation wins, a late older payload never regresses an established client, and a late newer payload heals forward. Readiness latches on the first successful install; a late-but-newer leg heals forward afterward. SSE is untouched — only the HTTP config-fetch path hedges. Both legs failing preserves the existing init-failure semantics (`on_init_failure`).
- **Feat (options): two additive hedge knobs.** `config_fetch_hedge_delay_ms` (default `2000`) is how long the hedge waits for the primary before also firing the secondary in parallel. `config_fetch_hedge_abort_ms` (default `6000`) is the per-leg hard-abort deadline on the hedged path; it must exceed the longest healable primary latency so a late-but-newer primary heals forward, and must be below `init_timeout_ms` so the init-path heal leg is not clipped (the client logs a one-time warning at construction if `init_timeout_ms <= config_fetch_hedge_abort_ms` with a secondary leg configured). The existing `config_fetch_timeout_ms` is unchanged and still governs the sequential / single-URL fetch path.
- **Backward-compatible behavioral notes (additive minor).** (1) In a fast-both topology where both legs answer well inside the hedge delay, `resolved_from` may now report `"primary"` where 1.0.0's sequential fetch could report `"secondary"` — a fast healthy primary now always wins. (2) On a heal-forward (a late newer leg landing after readiness latched), an **extra** post-ready `on_update` config-update callback may fire as the client converges on the higher generation. (3) ETags are now tracked **per leg** rather than as a single shared value, so a 304 from one leg can no longer mask the other and the two concurrent legs no longer race on a shared ETag.
- **Install-guard carve-out for unversioned snapshots:** a delivery payload whose `generation` is absent or `<= 0` (e.g. from a server that predates the generation watermark) is installed by an established client rather than rejected as older. Defensive back-compat guard — with servers that emit true generations it never triggers.

## 1.0.0 - 2026-06-06

- **Stable 1.0.0 release.** The Quonfig Ruby SDK is now declared stable. No API or
  behavior changes from 0.0.21 — this is a coordinated 1.0.0 version stamp across
  the entire Quonfig SDK family.

## 0.0.21 - 2026-06-02

- **Dev-context injection is now default-on (qfg-bw7g.5).** `enable_quonfig_user_context` now defaults to `nil` (unset). When left unset it defaults to **on**, gated solely by the presence of `~/.quonfig/tokens.json`; the loader no-ops without that file, so this stays inert in production. New `dev_context_enabled?` precedence: explicit `enable_quonfig_user_context` option ?? `QUONFIG_DEV_CONTEXT` env (`true`/`false`) ?? `true`. Pass `enable_quonfig_user_context: false` or set `QUONFIG_DEV_CONTEXT=false` to opt out.

## 0.0.20 - 2026-05-29

- **Fix (delivery): derive evaluator env from `meta.environment` in HTTP+SSE delivery mode (qfg-xpln.2).** Per-environment overrides were not being applied when the SDK ran in delivery mode (HTTP fetch + SSE stream). The evaluator now derives its `env_id` from the authoritative `meta.environment` carried on every delivery envelope, so environment-scoped rules and overrides resolve correctly against the environment api-delivery actually served — matching datadir-mode behavior.
- **Fix (options): an explicit environment pin is datadir-only; ignored in delivery mode with a WARN (qfg-pinh).** In delivery mode the served envelope's `meta.environment` is authoritative — the environment is decided server-side by api-delivery, not by the client. A client-supplied environment pin (`with_environment` / `QUONFIG_ENVIRONMENT`) is therefore only meaningful in datadir mode. In delivery mode the pin is now ignored and a one-time WARN is logged so the conflict is visible rather than silently misleading.

## 0.0.19 - 2026-05-28

- **Deprecation (context): `in_context` is now a deprecated alias of `with_context` (qfg-e0kk).** The two methods have always been runtime-identical — both accept a properties hash and either yield a `Quonfig::BoundClient` to a given block or return the BoundClient directly. As part of the sdk-1.0 unification, every SDK in the family is converging on the `with_context` family; sdk-ruby keeps `in_context` as a YARD-`@deprecated` alias for the 1.0.0 cycle so existing customer code (especially Prefab-fork lineage call sites) keeps working without a runtime warning. Implementation collapses to a one-line forward (`in_context` now calls `with_context`), and the README example is updated to use `with_context`. Slated for removal in 2.0.0.
- **Feat (options): rename `initialization_timeout_sec` → `init_timeout_ms` (qfg-39za).** Of the six SDKs, only sdk-ruby (and sdk-python, also being renamed) expressed this in seconds; sdk-node uses `initTimeout` (ms), sdk-javascript uses `timeout` (ms), sdk-java uses `Duration`. Picking `init_timeout_ms` as the canonical snake_case name lets sdk-ruby and sdk-python converge. The default is unchanged in wall-clock terms: `init_timeout_ms: 10_000` (previously expressed as `initialization_timeout_sec: 10`). The legacy `initialization_timeout_sec` kwarg and accessor are kept as deprecated aliases for one minor cycle; passing `initialization_timeout_sec:` (seconds) is forwarded transparently as `* 1000` into the ms-based storage, and reading `Options#initialization_timeout_sec` returns the configured timeout in seconds. Will be removed in a future minor release.
- **Feat (options): rename `enable_polling` → `fallback_poll_enabled`, `poll_interval` → `fallback_poll_interval_ms` (qfg-thsn).** The old names predated the SSE+fallback architecture and read as "always poll", but the actual behavior since 0.0.4 has been "poll only when SSE is unavailable for >= 2x the interval". The new names match sdk-node / sdk-python / sdk-java. Defaults are unchanged: `fallback_poll_enabled: true`, `fallback_poll_interval_ms: 60_000` (previously expressed as 60 seconds). The legacy `enable_polling` and `poll_interval` kwargs and accessors are kept as deprecated aliases for one minor cycle; passing `poll_interval:` (seconds) is forwarded transparently as `poll_interval * 1000` into the new ms-based storage, and reading `Options#poll_interval` returns the configured interval in seconds. Will be removed in a future minor release.

## 0.0.18 - 2026-05-21

- **Fix (SSE): give Net `read_timeout` headroom over the watchdog deadline (qfg-6y44).** `stream_once` armed two read deadlines at the identical `sse_read_timeout` value: `Net::HTTP#read_timeout` and the `ReadDeadlineWatchdog`. On the body read both were live, and the watchdog carries up to `POLL_INTERVAL` (0.25 s) of polling latency on top of its deadline — so when Net's (unreliable on the `read_body` path) stdlib timeout did fire, it could beat the watchdog and surface a `Net::ReadTimeout` instead of the `SSEReadDeadlineExceeded` the SDK is instrumented around. A new `READ_TIMEOUT_HEADROOM` (30 s) keeps Net's `read_timeout` as a redundant backstop while guaranteeing the watchdog fires first.
- **Fix (datadir): coerce int/double config values to numbers at load time (qfg-38sf.8).** Config files store `int`/`double` Value fields as JSON strings (`{"type":"int","value":"123"}`). api-delivery normalizes these to real numbers at config-load time (`Value.UnmarshalJSON`), so every HTTP/SSE envelope already carries JSON numbers — but the datadir loader read the files directly and passed the strings through verbatim. `Quonfig::Datadir` now runs a generic recursive `coerce_numeric_values` walk over each parsed config document before projecting it to a `ConfigResponse`: any Value node (`type` of `"int"`/`"double"` with a String `value`) is coerced via `Integer(value, 10)` / `Float(value)`, covering `default.rules[].value`, environment rules, `criteria[].valueToMatch`, weighted-value arms, and variants. An unparseable numeric string is left untouched (passthrough — never raises). Brings the datadir loader in line with sdk-go and api-delivery so the loaded envelope always carries real numbers regardless of who consumes it.
- **CI: pin `integration-test-data` to v2026.05.20 and guard against stale generated tests (#12).** The integration suite now resolves its YAML specs from a pinned tag, and a guard fails the build if the generated tests drift from the templates.
- **CI: skip the Chaos workflow on Dependabot PRs and de-flake the datadir-reload test (8f60d9c).**
- **Dependency bumps (CI actions):** `actions/setup-go` 5.6.0 → 6.4.0 (#7), `actions/checkout` 4.3.1 → 6.0.2 (#8), `actions/upload-artifact` 4.6.2 → 7.0.1 (#9), `ruby/setup-ruby` 1.306.0 → 1.310.0 (#10).

## 0.0.17 - 2026-05-19

- **Feat (datadir): opt-in `data_dir_auto_reload` (qfg-mol-2da).** Datadir mode previously loaded the workspace once at construction and served purely from memory. Set `data_dir_auto_reload: true` to have the SDK watch the configured `datadir`, re-read `Quonfig::Datadir.load_envelope`, and fire the existing `on_update` callback whenever files change. Adds `listen ~> 3.8` (FSEvents on macOS, inotify on Linux, polling fallback on Windows) as a runtime dep. Behavior: parse-then-swap (a failed parse keeps the previous envelope and skips the callback), debounced (`data_dir_auto_reload_debounce_ms`, default 200 ms — bursts coalesce to one reload), and gracefully downgrades when watch registration fails (read-only fs, immutable container, missing native backend). Symlinked datadirs are resolved to their real path before watching. Default is `false`; opt-in only.
- **Feat (datadir + fork): auto-restart the watcher across `fork(2)` (qfg-mol-2da).** The watcher uses a background thread, which does not survive fork. The existing `Process._fork` hook (qfg-ryov, Ruby 3.1+) now also tears the datadir watcher down in the parent before fork and rebuilds a fresh one on the same `Client` in each child — no customer wiring required for Puma clustered mode, Unicorn, Sidekiq's parent-forks-workers model, Resque, or Spring. Ruby 3.0 customers continue to use the documented `Quonfig.fork` pattern in `on_worker_boot`, which rebuilds the watcher alongside the rest of the client.

## 0.0.16 - 2026-05-15

- **Feat (SSE): replace `ld-eventsource` with an SDK-owned reconnect loop (qfg-35sm).** sdk-ruby was the outlier among the four backend SDKs — sdk-go, sdk-node, and sdk-python all own their reconnect loop, only sdk-ruby handed it off to a library and scraped its log output to observe reconnects. The wire format we actually consume (plain JSON envelopes in single-line `data:` frames, no named events, no retry directives) is trivial enough that an SDK-owned loop is clearer than the library wrapper. New `Quonfig::SSEConfigClient` (~520 LoC, `lib/quonfig/sse_config_client.rb`) handles connect/parse/reconnect end-to-end. `restart_total` is now incremented at exactly one site under a mutex — verifiable, not log-scraped. `ld-eventsource` and the transitive `http` gem are removed from the gemspec. `ReconnectCountingLogger` and the `sse_reconnect_reset_interval` option (both 0.0.15-era defensive scaffolding around upstream behavior) are deleted — the bugs they defended against don't exist when the SDK owns the loop. Chaos: 10/10 in a 36-min run (scenarios 02 silent-stall, 05 sse-down-fallback, 09 flapping kill-storm).
- **Fix (SSE): contain watchdog `Thread#raise` with `Thread.handle_interrupt` (qfg-tj18).** The new watchdog fires `Thread#raise(SSEReadDeadlineExceeded)` into the worker on a silent stall — the only reliable cross-platform way to unblock a Ruby thread blocked in `Net::HTTP`'s body-read on macOS. The decision to fire is mutex-guarded against `stop()`, but the raise itself is delivered at the worker's next interrupt checkpoint, which could be anywhere in the call stack. `run_loop`'s body now runs under `Thread.handle_interrupt(SSEReadDeadlineExceeded => :on_blocking)` so a late-landing raise can only land inside a blocking call; the `read_body` block explicitly switches to `:immediate`. A paranoid backstop `rescue` outside the until-`@stopped` loop ensures an escaped raise can never silently kill the worker.
- **Fix (SSE): isolate `on_envelope` callback exceptions (qfg-m3lk).** A buggy user-supplied listener that raised during envelope delivery used to propagate out of `read_body`, get caught by `run_loop` as a transport error, bump `restart_total`, and reconnect — a perpetual reconnect storm at api-delivery-sse driven by a customer code bug. The callback is now wrapped in `begin/rescue StandardError` at the invocation site; exceptions are logged with class + message + backtrace sample and the stream continues uninterrupted. `Interrupt` and `SystemExit` are deliberately not caught so `Ctrl-C` still works.
- **Fix (SSE): classify 401/403/404 as terminal errors (qfg-i5xv).** Non-200 responses used to be treated identically — `SSEHTTPStatusError` raised, `run_loop` rescued, `restart_total` bumped, backoff, retry, forever. For a bad SDK key (401) or revoked workspace (403) that was wasted load on api-delivery-sse with no recovery path short of a customer redeploy. New `SSEHTTPTerminalError` sentinel for 401/403/404; `run_loop` catches it, invokes `on_error`, exits the loop without bumping `restart_total`. Parent `Quonfig::Client` surfaces a terminal `:sse_terminal_failure` state distinct from transient `:error`. 429 and 5xx still retry.
- **Feat (fork): install `Process._fork` hook so SSE auto-restarts after fork (qfg-ryov).** Ruby threads do not survive `fork(2)`. Customers initializing `Quonfig::Client` in the Puma master (the `preload_app! true` / Rails `config.eager_load = true` convention) used to silently lose SSE in every worker child. New `Quonfig::ForkSafety` module prepends `Process._fork` and fans out across all live `Quonfig::Client` instances (tracked in an `ObjectSpace::WeakMap`): in the parent before the syscall, threaded components (SSE worker, polling supervisor, telemetry reporter) are torn down; in the child after the syscall, they are rebuilt. `@stopped` is preserved so a `stop()`-ed client stays stopped across fork. Covers `Process.fork` / `Kernel#fork`; `Process.spawn` and `system("...")` exec a new program so in-process state doesn't apply. Ruby 3.0 lacks `Process._fork` and is documented as requiring manual `before_fork` / `on_worker_boot` wiring.

## 0.0.15 - 2026-05-15

- **Fix (SSE): count ld-eventsource internal reconnects (qfg-ie49).** ld-eventsource auto-reconnects on a clean socket FIN *internally* and never fires `on_error`, so the qfg-ll6r on_error-based `restart_total` counter sat at 0 under flapping outages (chaos scenario 09 — proxy killed 5x in 30s). `restart_total` now counts actual reconnects from two mutually-exclusive sources: ld-eventsource internal reconnects (observed via a pass-through logger wrapper that watches the per-reconnect `"Will retry connection after"` info line — the only hook the library exposes) and SDK-driven reconnects in `@retry_thread`. `on_error` is no longer a counting source.
- **Fix (SSE): backoff reset interval (qfg-ie49).** New `sse_reconnect_reset_interval` option, default `1s`. ld-eventsource's 60s default lets the backoff run away under flapping — the SDK is mid-sleep when later kills land and never observes them. 1s mirrors sdk-python's reset-on-every-successful-connect behavior. Sustained outages still back off exponentially (`mark_success` is never called, so the reset never triggers).
- **Fix (SSE): make `ReconnectCountingLogger` raise-proof (qfg-cf52).** ld-eventsource calls the logger from inside a bare-`Thread` `run_stream` loop with several call sites unguarded by `rescue`. A throwing wrapper would kill the worker with `@stopped=false`, leaving `closed?` false forever — silently wedging the SSE stream (the intermittent chaos scenario 05 flake). Every wrapper step is now independently rescued.

## 0.0.14 - 2026-05-10

- **Feat: expose `variant` and `flag_metadata` on `EvaluationDetails` (qfg-9dbl).** OpenFeature's `EvaluationDetails` Ruby return type now carries the variant name and the flag-level metadata hash alongside the resolved value/reason. Brings sdk-ruby to parity with the other SDKs' detail surfaces and lets host apps (incl. the Ruby OpenFeature provider) read variant/metadata without re-fetching the config.
- **Test: regenerate integration tests from rubocop-clean templates (qfg-vrck).** The integration suite under `test/integration/` is now generated from templates that pass `bundle exec rubocop` on first emit, so future regenerations don't trigger a follow-up autofix commit.

## 0.0.13 - 2026-05-07

- **Feat: `IS_PRESENT` and `IS_NOT_PRESENT` targeting operators (qfg-7jnb.6).** Both take only `propertyName` (no `valueToMatch`). `IS_PRESENT` resolves the dotted path against the merged context and returns true iff the value is non-nil. Type-agnostic — empty string `""`, `0`, and `false` all count as **present**; only `nil` / missing keys (including missing nested paths) are absent. `IS_NOT_PRESENT` is the negation. Implemented explicitly without ActiveSupport's `present?` / `blank?`, which would have given the wrong semantics on `""` and `false`. Matches sdk-node, sdk-go, sdk-python, sdk-ruby, sdk-javascript wire behaviour. Closes the integration-test parity gap that left 7 RSpec/Minitest cases red since the operators landed in `integration-test-data`.

## 0.0.12 - 2026-05-03

- **Feat: pluggable `logger:` kwarg on `Quonfig::Client.new`.** Host apps can now pass `Rails.logger` (or any stdlib `Logger`-compatible instance) and have all SDK warnings/errors flow through it instead of bare stderr / SemanticLogger. Implemented as a class-level `Quonfig::InternalLogger.user_logger` override that all `LOG` constants respect at log-call time, so existing per-class `LOG` constants pick it up automatically. Duck-typed (responds to `debug`/`info`/`warn`/`error`); missing levels degrade gracefully. SemanticLogger auto-detection is unchanged when no logger is supplied. Also routes the two outlier `dev_context.rb` warns (file read / JSON parse failures) through `InternalLogger` so they pick up the host-supplied logger too. (qfg-mol-1qw.3)

## 0.0.11 - 2026-05-02

- **Fix (telemetry): SSE clientName attribution.** The SSE client was sending
  `X-Quonfig-SDK-Version: sdk-ruby-<version>`, which the api-telemetry parser
  splits on the first dash, so it landed as `clientName="sdk"`,
  `clientVersion="ruby-<version>"`. Now sends `ruby-<version>` to match
  `http_connection.rb`, so both transports attribute consistently as
  `clientName="ruby"`.
- **Release plumbing: drop juwelier, tag-triggered publish.** The gem is now
  built from a hand-written `quonfig.gemspec` that reads the version from
  `Quonfig::VERSION` (in `lib/quonfig/version.rb`) and lists shipped files
  explicitly. The `release.yml` workflow now fires on `v*` tag pushes, not
  every successful main build, and refuses to publish unless the tag matches
  `Quonfig::VERSION`. Together these eliminate the gemspec-vs-VERSION drift
  that prevented the original 0.0.11 publish (gem built as 0.0.10 internally
  while filename said 0.0.11) and the manifest-drift bug from qfg-e588.

## 0.0.10 - 2026-05-01

- **BREAKING (env): `QUONFIG_TELEMETRY_URL` and `QUONFIG_API_URLS` env vars
  removed.** Replaced by a single `QUONFIG_DOMAIN` env var (default
  `quonfig.com`) that derives api, sse, and telemetry URLs uniformly. e.g.
  `QUONFIG_DOMAIN=quonfig-staging.com` → `https://primary.quonfig-staging.com`,
  `https://stream.primary.quonfig-staging.com`,
  `https://telemetry.quonfig-staging.com`. Mirrors the CLI's
  `domain-urls.ts` convention and matches sdk-go / sdk-node. Resolution order
  (highest wins): explicit `api_urls:` / `telemetry_url:` kwargs >
  `QUONFIG_DOMAIN` > hardcoded default. Fixes qfg-w6gg, where the prior
  primary-prefix regex silently fell through to prod telemetry on staging
  hosts. The new `Quonfig::Options#init` also accepts an explicit
  `telemetry_url:` kwarg (was previously documented but not wired up).
- **Default `api_urls` now includes secondary.** Was `[primary]`, now
  `[primary, secondary]` to match every other SDK and provide failover.
- **Release plumbing: pre-publish smoke check (qfg-e588).** The Rakefile
  `:release` task and the `release.yml` workflow now run
  `scripts/smoke_check.sh` after `gem build` and before `gem push`. The
  script installs the freshly built `.gem` into a sandbox `GEM_HOME` and
  shells out to `ruby -rquonfig -e 'puts Quonfig::VERSION'`. If the
  require fails or the version mismatches, the publish aborts. This is
  the prevention measure for qfg-e588, where 0.0.9 was published with a
  stale gemspec manifest missing `lib/quonfig/evaluation_details.rb` and
  every consumer hit `LoadError` at install time.

## 0.0.8 - 2026-04-26

- **Fix (gemspec): drop deleted `scripts/` entry from manifest** — regenerated
  juwelier gemspec so `gem build` no longer fails on the missing
  `scripts/generate_integration_tests.rb` file. Also untracked stray
  `.DS_Store`. v0.0.7 was tagged but never published due to this bug.

## 0.0.7 - 2026-04-26

- **New: `client.enabled?` / `client.default` / `client.client_construction` integration helpers** —
  Adds aggregator helpers used by the cross-SDK post + telemetry integration suites.
- **New: telemetry eval-summaries aggregator + `at_exit` drain (qfg-9x7)** —
  Periodically batches evaluation summaries and drains them on process exit so
  short-lived scripts still report telemetry.
- **New: context telemetry aggregators ported from sdk-node** — context shapes
  and example-contexts ship through the same aggregator path as sdk-node and
  sdk-go.
- **New errors: `DecryptionError`, `MissingEnvironmentError`,
  `InvalidEnvironmentError`** — explicit error classes raised from the resolver
  and datadir loaders.
- **Resolver: provided ENV_VAR resolution + coercion (qfg-08q)** — config values
  marked `provided` now resolve from the environment at evaluation time and are
  coerced to the declared value type.
- **Fix (resolver): raise on missing key, decode weighted/duration/decryption** —
  `get_or_raise` now raises `MissingDefaultError` for unknown keys, and weighted /
  duration / decryption value types decode correctly through the JSON resolver.
- **Fix (context): `grouped_key` drops anonymous contexts** — anonymous contexts
  are no longer mixed into the grouped-context key, matching sdk-node and sdk-go.

## 0.0.6 - 2026-04-22

- **New: `Quonfig::StdlibFormatter` + `client.stdlib_formatter(logger_name:)`** —
  Ruby's built-in `::Logger` now gets drop-in dynamic log-level gating,
  on par with the existing SemanticLogger integration. The client helper
  returns a Proc matching the stdlib `logger.formatter =` contract
  (`(severity, datetime, progname, msg) -> String`). For each log call
  the proc evaluates `should_log?(logger_path: logger_name || progname,
  desired_level: severity)` and either formats the record or returns an
  empty string (which `::Logger` writes as zero bytes, suppressing the
  line). `logger_name` flows into `quonfig-sdk-logging.key` verbatim —
  no normalization — so customer rules target exact class names.
  Raises `Quonfig::Error` if `logger_key` was not set at init. Parallels
  sdk-node's Winston formatter, sdk-python's `logging.Filter`, and
  sdk-go's `slog.Handler`. Closes Stage 2 of the per-SDK logger-path
  rollout.

## 0.0.5 - 2026-04-22

- **BREAKING — SemanticLoggerFilter context key renamed.** The filter
  previously exposed the logger name under
  `{ 'quonfig' => { 'logger-name' => '<normalized>' } }`. It now uses
  `{ 'quonfig-sdk-logging' => { 'key' => '<verbatim name>' } }` so that
  all SDKs (node, go, ruby, python) share one top-level context name.
  Any customer rules that match on the old `quonfig.logger-name` property
  must be rewritten to match `quonfig-sdk-logging.key`.
- **BREAKING — logger name normalization removed.** The filter no longer
  converts `MyApp::Services::Auth` → `my_app.services.auth`. Native Ruby
  class names are passed through verbatim. Rules should target the exact
  class name (e.g. `PROP_STARTS_WITH_ONE_OF "MyApp::Services::"`).
- **New: `logger_key` client option** (snake_case) — pass to
  `Quonfig::Options.new(logger_key: 'log-level.my-app')` or via
  `Quonfig.init`. Declares the Quonfig config key the higher-level
  `should_log?` helper evaluates for every log call.
- **New: `client.should_log?(logger_path:, desired_level:, contexts:)`** —
  Reforge-style convenience on top of `get`. Evaluates `logger_key` with
  `{ 'quonfig-sdk-logging' => { 'key' => logger_path } }` merged into the
  caller's contexts, then compares the returned level to `desired_level`.
  Raises `Quonfig::Error` if `logger_key` was not set at init. Parallels
  sdk-node's `shouldLog({loggerPath})` and sdk-go's `ShouldLogPath`.
- Stage 1 of the per-SDK logger-path rollout (after sdk-node 0.0.14 and
  sdk-go 0.0.10 shipped the same shape).

## 0.0.4 - 2026-04-22

- **Fix (P0 from test-ruby friction log):** Network mode is now wired through
  `Client`. Previously, `Quonfig.init` with just `QUONFIG_BACKEND_SDK_KEY`
  succeeded silently against an empty store; `get` and `enabled?` returned
  the default for every key because no HTTP fetch ever happened. Now:
  - On `Client#initialize` (when neither `datadir:` nor `store:` is passed)
    we do a synchronous HTTP GET against the first `api_urls[0]` (failing
    over to secondaries), bounded by `initialization_timeout_sec` (default
    10s). `on_init_failure` decides raise vs continue with empty store.
  - `enable_sse` (default `true`) subscribes to `{stream.*}/api/v2/sse/config`
    and applies incremental envelopes to the live `ConfigStore`.
  - `enable_polling` (default `true`) starts a background poller IFF SSE did
    not start successfully. This avoids double-fetching when SSE is healthy
    while still refreshing in proxied / SSE-blocked environments. Interval
    comes from `Options#poll_interval` (default 60s).
  - `Client#stop` now closes the SSE connection and kills the poll thread.
- Adds `Options#poll_interval` (default 60s); previously missing from the
  Options surface despite being documented.
- `ConfigLoader` now populates the `ConfigStore` directly on each successful
  fetch, so the Evaluator/Resolver see the new configs immediately (wire
  path matches sdk-node/sdk-go — `ConfigResponse` envelope JSON). (qfg-s7h)

## 0.0.3 - 2026-04-22

- **Release plumbing only** — no functional changes. Renames the release
  workflow from `push_gem.yml` to `release.yml` to match the Trusted
  Publisher record on rubygems.org, and restores the dynamic
  `s.version = File.read("VERSION")` pattern in the gemspec so future
  version bumps are a one-line VERSION edit (Juwelier's regen had
  hardcoded it). First publish via the automated trusted-publishing flow.

## 0.0.2 - 2026-04-22

- **Fix:** SSE client now connects to `/api/v2/sse/config` to match the server route and other Quonfig SDKs (was `/api/v2/sse`, which would have failed at runtime against api-delivery). (qfg-uq8)
- **Test cleanup:** removed two unused Prefab-era integration tests in `test_sse_config_client.rb` that targeted `goatsofreforge.com` and the dead `test/integration_test.rb` helper class. (qfg-9u6)

## 0.0.1 - 2026-04-21

- **Rename:** gem renamed from `sdk-reforge` to `quonfig`; top-level module `Reforge` → `Quonfig`. First release of the Quonfig Ruby SDK; version reset to `0.0.1` under the new gem name.
- **Env vars:** canonical names are now `QUONFIG_BACKEND_SDK_KEY`, `QUONFIG_DIR`, `QUONFIG_DATASOURCES`, `QUONFIG_API_URLS`. Legacy `REFORGE_*` / `PREFAB_*` env vars are no longer read.
- **BREAKING:** option `sources:` renamed to `api_urls:` (matches other Quonfig SDKs). No alias/deprecation — 0.0.x strategy. Env var `QUONFIG_SOURCES` renamed to `QUONFIG_API_URLS`.
- **BREAKING:** `DEFAULT_API_URLS` is now `['https://primary.quonfig.com']` (was `[primary, secondary]`). SSE stream URLs are derived by prepending `stream.` to each api_url hostname (see `Quonfig::Options.derive_stream_url`).
- **Requires:** `require 'sdk-reforge'` → `require 'quonfig'`.

## 1.12.0 - 2025-10-31

- Restore log level functionality with LOG_LEVEL_V2 support
- Make SemanticLogger optional - SDK now works with or without it
- Add stdlib Logger support as alternative to SemanticLogger
- Add InternalLogger that automatically uses SemanticLogger or stdlib Logger
- Add `logger_key` initialization option for configuring dynamic log levels
- Add `stdlib_formatter` method for stdlib Logger integration

## 1.11.2 - 2025-10-07

- Address OpenSSL issue with vulnerability to truncation attack

## 1.11.1 - 2025-10-06

- quiet logging for SSE reconnections
- let the SSE::Client handle the Last-Event-ID header

## 1.10.0 - 2025-10-02

- require `base64` for newest ruby versions
- look for `REFORGE_BACKEND_SDK_KEY` and `REFORGE_DATAFILE`

## 1.9.2 - 2025-10-02

- Fix bug in row index calculation for the evaluation summary data

## 1.9.1 - 2025-10-01

- Fix entrypoint


## 1.9.0 - 2025-08-23

- Moved to reforge gem name `sdk-reforge`
- Add automated gem publishing via GitHub Actions trusted publishing
- Add support for `reforge.current-time` virtual context
- Dropped the previous implementation of dynamic logging support
- Removed local file loading based on prefab-envs

## 1.8.9 - 2025-04-15

- Fix support for virtual context `prefab.current-time` [#229]

## 1.8.8 - 2025-02-28

- Add conditional fetch support for configurations [#226]
- Operator support for string starts with, contains [#212]
- Operator support for regex, semver (protobuf update) [#215]
- Operator support for date comparison (before/after) [#221]
- Operator support for numeric comparisons [#220]


## 1.8.7 - 2024-10-25

- Add option symbolize_json_names [#211]


## 1.8.6 - 2024-10-07

- Fix deprecation warning caused by x_datafile being set by default [#208]

## 1.8.5 - 2024-09-27

- Fix JS bootstrapping and improve performance [#206]
- Promote `datafile` from `x_datafile` [#205]

## 1.8.4 - 2024-09-19

- Use `stream` subdomain for SSE [#203]

## 1.8.3 - 2024-09-16

- Add JavaScript stub & bootstrapping [#200]

## 1.8.2 - 2024-09-03

- Forbid bad semantic_logger version [#198]

## 1.8.1 - 2024-09-03

- Fix SSE reconnection bug [#197]

## 1.8.0 - 2024-08-22

- Load config from belt and failover to suspenders [#195]

## 1.7.2 - 2024-06-24

- Support JSON config values [#194]

## 1.7.1 - 2024-04-11

- Ergonomics [#191]

## 1.7.0 - 2024-04-10

- Add duration support [#187]

## 1.6.2 - 2024-03-29

- Fix context telemetry when JIT and Block contexts are combined [#185]
- Remove logger prefix [#186]

## 1.6.1 - 2024-03-28

- Performance optimizations [#178]
- Global context [#182]

## 1.6.0 - 2024-03-27

- Use semantic_logger for internal logging [#173]
- Remove Prefab::LoggerClient as a logger for end users [#173]
- Provide log_filter for end users [#173]

## 1.5.1 - 2024-02-22

- Fix: Send context shapes by default [#174]

## 1.5.0 - 2024-02-12

- Fix potential inconsistent Context behavior [#172]

## 1.4.5 - 2024-01-31

- Refactor out a `should_log?` method [#170]

## 1.4.4 - 2024-01-26

- Raise when ENV var is missing

## 1.4.3 - 2024-01-17

- Updated proto definition file

## 1.4.2 - 2023-12-14

- Use reportable value even for invalid data [#166]

## 1.4.1 - 2023-12-08

- Include version in `get` request [#165]

## 1.4.0 - 2023-11-28

- ActiveJob tagged logger issue [#164]
- Compact Log Format [#163]
- Tagged Logging [#161]
- ContextKey logging thread safety [#162]

## 1.3.2 - 2023-11-15

- Send back cloud.prefab logging telemetry [#160]

## 1.3.1 - 2023-11-14

- Improve path of rails.controller logging & fix strong param include [#159]

## 1.3.0 - 2023-11-13

- Less logging when wifi is off and we load from cache [#157]
- Alpha: Add Provided & Secret Support [#152]
- Alpha: x_datafile [#156]
- Add single line action-controller output under rails.controller [#158]

## 1.2.1 - 2023-11-01

- Update protobuf definitions [#154]

## 1.2.0 - 2023-10-30

- Add `Prefab.get('key')` style usage after a `Prefab.init()` call [#151]
- Add `add_context_keys` and `with_context_keys` method for LoggerClient [#145]

## 1.1.2 - 2023-10-13

- Add `cloud.prefab.client.criteria_evaluator` `debug` logging of evaluations [#150]
- Add `x_use_local_cache` for local caching [#148]
- Tests run in RubyMine [#147]

## 1.1.1 - 2023-10-11

- Migrate happy-path client-initialization logging to `DEBUG` level rather than `INFO` [#144]
- Add `ConfigClientPresenter` for logging out stats upon successful client initialization [#144]
- Add support for default context [#146]

## 1.1.0 - 2023-09-18

- Add support for structured logging [#143]
  - Ability to pass a hash of key/value context pairs to any of the user-facing log methods

## 1.0.1 - 2023-08-17

- Bug fix for StringList w/ ExampleContextsAggregator [#141]

## 1.0.0 - 2023-08-10

- Removed EvaluatedKeysAggregator [#137]
- Change `collect_evaluation_summaries` default to true [#136]
- Removed some backwards compatibility shims [#133]
- Standardizing options [#132]
  - Note that the default value for `context_upload_mode` is `:periodic_example` which means example contexts will be collected.
    This enables easy variant override assignment in our UI. More at https://prefab.cloud/blog/feature-flag-variant-assignment/

## 0.24.6 - 2023-07-31

- Logger Client compatibility [#129]
- Replace EvaluatedConfigs with ExampleContexts [#128]
- Add ConfigEvaluationSummaries (opt-in for now) [#123]

## 0.24.5 - 2023-07-10

- Report Client Version [#121]

## [0.24.4] - 2023-07-06

- Support Timed Loggers [#119]
- Added EvaluatedConfigsAggregator (disabled by default) [#118]
- Added EvaluatedKeysAggregator (disabled by default) [#117]
- Dropped Ruby 2.6 support [#116]
- Capture/report context shapes [#115]
- Added bin/console [#114]

## [0.24.3] - 2023-05-15

- Add JSON log formatter [#106]

# [0.24.2] - 2023-05-12

- Fix bug in FF rollout eval consistency [#108]
- Simplify forking [#107]

# [0.24.1] - 2023-04-26

- Fix misleading deprecation warning [#105]

# [0.24.0] - 2023-04-26

- Backwards compatibility for JIT context [#104]
- Remove upsert [#103]
- Add resolver presenter and `on_update` callback [#102]
- Deprecate `lookup_key` and introduce Context [#99]

# [0.23.8] - 2023-04-21

- Update protobuf [#101]

# [0.23.7] - 2023-04-21

- Guard against ActiveJob not being loaded [#100]

# [0.23.6] - 2023-04-17

- Fix bug in FF rollout eval consistency [#98]
- Add tests for block-form of logging [#96]

# [0.23.5] - 2023-04-13

- Cast the value to string when checking presence in string list [#95]

# [0.23.4] - 2023-04-12

- Remove GRPC [#93]

# [0.23.3] - 2023-04-07

- Use exponential backoff for log level uploading [#92]

# [0.23.2] - 2023-04-04

- Move log collection logs from INFO to DEBUG [#91]
- Fix: Handle trailing slash in PREFAB_API_URL [#90]

# [0.23.1] - 2023-03-30

- ActiveStorage not defined in Rails < 5.2 [#87]

# [0.23.0] - 2023-03-28

- Convenience for setting Rails.logger [#85]
- Log evaluation according to rules [#81]

# [0.22.0] - 2023-03-15

- Report log paths and usages [#79]
- Accept hash or keyword args in `initialize` [#78]
