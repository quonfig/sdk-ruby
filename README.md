# quonfig

Ruby SDK for [Quonfig](https://quonfig.com) — Feature Flags, Live Config, and Dynamic Log Levels.

> **Note:** This SDK is stable (v1) and follows [Semantic Versioning](https://semver.org): breaking changes to the public API land only in a major (`x.0.0`) release.

## Installation

Add the gem to your Gemfile:

```ruby
gem 'quonfig'
```

Or install directly:

```bash
gem install quonfig
```

## Quickstart

```ruby
require 'quonfig'

client = Quonfig::Client.new(sdk_key: ENV['QUONFIG_BACKEND_SDK_KEY'])

# Feature flags
if client.enabled?('new-dashboard')
  # show new dashboard
end

# Typed config values
limit   = client.get_int('rate-limit')
name    = client.get_string('app.display-name')
regions = client.get_string_list('allowed-regions')

# Context-aware evaluation — pass a context hash with `context:`
value = client.get_string('homepage-hero', context: { user: { key: 'user-123', country: 'US' } })
```

## Context

Contexts are hashes grouped by scope (`user`, `team`, `device`, etc.). You can
attach a context in three ways:

### 1. Per-call context

```ruby
client.get_bool('beta-feature', context: { user: { key: 'user-123', plan: 'pro' } })
```

### 2. `with_context` block

With a block, `with_context` yields a `BoundClient` that carries the supplied
context. The context applies only to calls made on that yielded client
(`bound` below). It is not ambient: `client.get_*` or `Quonfig.get` calls inside
the block do not see it. The block's return value is returned from
`with_context`.

```ruby
result = client.with_context(user: { key: 'user-123', plan: 'pro' }) do |bound|
  {
    hero:   bound.get_string('homepage-hero'),
    limit:  bound.get_int('rate-limit'),
    beta?:  bound.enabled?('beta-feature')
  }
end
```

### 3. `with_context` — BoundClient for repeated lookups

Called without a block, `with_context` returns an immutable `BoundClient` that
carries the context on every call. Useful when you want to pass a
context-bound handle down the stack.

```ruby
bound = client.with_context(user: { key: 'user-123', plan: 'pro' })

bound.get_string('homepage-hero')
bound.enabled?('beta-feature')
bound.get_int('rate-limit')
```

> `in_context` is a deprecated alias of `with_context` kept for backward
> compatibility through 1.0.0. New code should use `with_context`.

### Developer context (on by default)

On a machine where someone ran `qfg login`, the SDK reads the signed-in email
from `~/.quonfig/tokens.json` and adds it to every evaluation as
`quonfig-user.email`, so rules can target it and it reaches telemetry example
contexts; pass `enable_quonfig_user_context: false` or set
`QUONFIG_DEV_CONTEXT=false` to turn it off. Servers without that file are
unaffected, and a `quonfig-user` context you pass in `global_context:`
replaces it.

## Datadir / offline mode

For tests, CI, or air-gapped environments, point the client at a local workspace
directory instead of the Quonfig API. In datadir mode the SDK loads JSON config
files from disk — config delivery does no network I/O at all: no config fetch,
no SSE stream, no polling.

```ruby
client = Quonfig::Client.new(
  datadir:     '/path/to/workspace',
  environment: 'production'
)

client.get_bool('feature-x')
```

You can also set `QUONFIG_DIR` in the environment and omit the `datadir:`
option; when `QUONFIG_DIR` is set the SDK switches to datadir mode
automatically. `environment` is required in datadir mode — it can be provided
via the option or via `QUONFIG_ENVIRONMENT`.

```bash
export QUONFIG_DIR=/path/to/workspace
export QUONFIG_ENVIRONMENT=production
```

```ruby
client = Quonfig::Client.new  # reads QUONFIG_DIR + QUONFIG_ENVIRONMENT
```

### Telemetry in datadir mode

Usage telemetry is gated on **SDK-key presence, not on mode**. A datadir client
with an `sdk_key:` configured still reports evaluation summaries and context
telemetry to the telemetry service, exactly as a delivery-mode client does —
that combination is what makes flag usage visible in the Quonfig UI for services
that read config from a checked-out workspace.

A datadir client with **no** SDK key has no workspace to attribute telemetry to,
so it collects and sends nothing: fully offline, zero network I/O.

To run with a key but without telemetry, use the standard opt-outs:

```ruby
client = Quonfig::Client.new(
  datadir:                      '/path/to/workspace',
  environment:                  'production',
  sdk_key:                      ENV['QUONFIG_BACKEND_SDK_KEY'],
  collect_evaluation_summaries: false,
  context_upload_mode:          :none
)
```

> Changed in 1.3.0: before 1.3.0 a datadir sent nothing even with a valid SDK
> key. See the CHANGELOG.

## Datadir mode: auto-reload on file changes

In datadir mode the SDK loads the workspace once at construction time and then
serves config purely from memory. Opt in to `data_dir_auto_reload: true` to
have the SDK watch the directory and re-read the envelope whenever files
change — an editor save, a `git pull`, or a build step that rewrites the
workspace.

```ruby
client = Quonfig::Client.new(
  datadir:              '/path/to/workspace',
  environment:          'development',
  data_dir_auto_reload: true # off by default — must be opted in
)

client.on_update do
  puts 'Quonfig configs reloaded from disk'
end

# Edit a file under /path/to/workspace and on_update fires within ~200ms.

# On shutdown, stop stops the watcher and cancels any pending debounce.
client.stop
```

### When to enable

- Local development with the datadir checked out from git.
- Self-hosted servers that `git pull` the datadir on a schedule.
- CI jobs that mutate the datadir between assertions.

### When NOT to enable

- **Read-only / immutable filesystems** (some containers, scratch images,
  AWS Lambda). Watch registration may fail; the SDK degrades gracefully
  (logs the error and continues serving the envelope it loaded at init time)
  but you're paying for nothing.
- **Build-time-embedded workflows** where the datadir is bundled into the
  artifact and never changes at runtime. Watching wastes a thread and a
  native-backend handle.
- **Production paths where reload timing matters** — e.g. you'd rather pin
  the envelope you shipped with and roll forward through a redeploy than
  have it shift under traffic.

Default is `false`; datadir mode is silent until you opt in.

### Behavior contract

- **Parse-then-swap.** If the new envelope fails to parse (truncated write,
  mid-`git pull` state, invalid JSON), the SDK logs the error and **keeps
  serving the previous envelope**. `on_update` is _not_ fired on parse
  failure — only on a successful swap.
- **Debounced.** Bursts of filesystem events (atomic-rename editor saves,
  `git pull` touching dozens of files) coalesce into a single re-read.
  Default window: **200ms** — long enough to absorb the 3–5 events a typical
  editor emits in <50ms, short enough that interactive edits feel immediate.
  Tune via `data_dir_auto_reload_debounce_ms` if you need a different
  window.
- **Graceful degrade.** If watch registration fails (read-only fs, immutable
  container, missing native backend), the SDK logs and continues without
  watching — it does **not** raise from the constructor.
- **Symlinks.** The watcher resolves `datadir` to its real path at start
  time. Editing the file the symlink points at _is_ detected; atomic flips
  that retarget the link itself are **not**.
- **Shutdown.** `client.stop` stops the watcher and cancels any pending
  debounce. There is no separate handle to manage — the watcher lifecycle
  is tied to the client.

### Fork safety (Puma cluster, Unicorn, Resque, Sidekiq)

The auto-reload watcher uses a background thread, which — like any Ruby
thread — does not survive `fork(2)`. **You do not need to wire this up
manually on Ruby 3.1+.** After a fork, the child re-loads the workspace from
disk and registers a fresh watcher on its first use of the client (see [Rails
integration](#rails-integration) below); a child that never uses the client
starts no watcher at all. The parent's watcher is left alone and keeps
working. This covers Puma clustered mode, Unicorn, Resque, Spring, and manual
`fork { ... }` calls — including a `fork` inside a Sidekiq job.

On Ruby 3.0 (no `Process._fork`), follow the manual `on_worker_boot` pattern
in the [Rails integration](#rails-integration) section — `Quonfig.fork`
rebuilds the full client, including the datadir watcher, in the child.

### Tuning the debounce window

```ruby
Quonfig::Client.new(
  datadir:                          '/path/to/workspace',
  data_dir_auto_reload:             true,
  data_dir_auto_reload_debounce_ms: 1000 # wait a full second after the last event
)
```

The default (200 ms) is tuned for interactive editing. Raise it if you have
a noisy producer (continuously regenerating files) and you'd rather see one
reload per second than per save. Lower it only if you've measured that 200 ms
is meaningfully too slow for your use case.

See the [open-source / local how-to](https://docs.quonfig.com/docs/how-tos/open-source-local)
for the cross-SDK story (sdk-node, sdk-go, sdk-ruby, sdk-python, sdk-java).

## Secrets

Secrets live in your workspace's `secrets/` directory as qf1 or qf2 values
(`qf1:<KEYSET>:<fingerprint>:<payload>`, `qf2:...`), encrypted to a public
key and then sealed with HKDF-SHA256 and AES-256-GCM. qf1 uses X25519; qf2,
the post-quantum format, uses the X-Wing KEM (ML-KEM-768 together with
X25519). You create and change them with the `qfg` CLI; the SDK only
decrypts, and picks the format from the value's prefix. Read one like any
string config:

```ruby
client.get_string('stripe.webhook.secret')
```

The private keys come from the environment variable named by the value's
keyset, for example `QUONFIG_KEYSET` or `QUONFIG_KEYSET_PROD` (names match
`^QUONFIG_KEYSET(_[A-Z0-9]+)*$`). It holds one or more `qf1-priv-...` and
`qf2-priv-...` entries, in any order, separated by commas; spaces, tabs and
newlines around an entry are ignored. A private key of a newer secret format
(`qf3-priv-...`, `qf10-priv-...`) is skipped with one warning naming the
keyset, the entry's position and its version, so a keyset can hold a newer
key beside the keys this SDK reads. Any other entry, including a truncated or
otherwise malformed `qf2-priv-` entry, makes the keyset invalid, and then
every secret on it fails, qf1 ones included: paste a `qf2-priv-` entry whole
(52 characters). The SDK finds the key by keyset name, format and
fingerprint (a qf1 value never tries a qf2 key, nor the reverse) and never
tries keys one after another, and it never reads any other variable for a
secret.

- **Decryption is lazy, per value.** Startup never reads a keyset. A missing
  or unparseable keyset, or a key this runtime does not hold, fails only the
  secrets that need it, with `Quonfig::Errors::DecryptionError` (so a typed
  getter with a `default:` returns the default, as for any decryption
  failure). The message names the config key, the format and error class
  (for example `qf1 key_not_held`), the keyset and the fingerprints held and
  needed; it never contains key material, the keyset's value or the secret.
  An invalid keyset name is reported by its length, never quoted. Detect the
  failure by class (`DecryptionError`) and `DecryptionError#code` (the
  class name, for example `"key_not_held"`), not by parsing the text.
  `DecryptionError#qf1_code` is an alias of `code`.
- **Datadir mode** reads `secrets/` after the other directories, so a secret
  replaces a document with the same key in `configs/`. A file in `secrets/`
  that is not a secret document (not JSON, no key) is skipped with one
  warning naming its path, never its content.
- **Telemetry** reports secret evaluations with type `secret` and the value
  redacted (`*****` plus a short hash of the stored ciphertext), never the
  plaintext.
- **Platform.** X25519 needs Ruby 3.1+ with the openssl gem 3.0+ on OpenSSL
  1.1.1 or later; this gem requires Ruby 3.2. On a build without X25519
  (LibreSSL, an old openssl gem) the SDK still loads and serves every other
  config; the first secret read fails with a `DecryptionError` naming the
  requirement (`qf1 unsupported_platform`). The same applies when OpenSSL
  refuses X25519 at run time, for example in FIPS mode: each secret read
  fails, and the message names the runtime restriction, not your keys.
- **qf2 (post-quantum) platform.** Reading a qf2 value needs ML-KEM-768,
  SHA3-256 and SHAKE256: the **openssl gem 4.1 or later on OpenSSL 3.5 or
  later**. The openssl gem that ships with Ruby 3.2 to 3.4 is older, so add
  `gem 'openssl', '>= 4.1'` to your Gemfile and run on a Ruby built against
  OpenSSL 3.5+ (many Linux images still have OpenSSL 3.0). The SDK does not
  depend on it and raises no minimum: it checks once per process whether the
  runtime can do X-Wing. Where it cannot, everything else works, qf1 secrets
  included, and each qf2 secret fails with a `DecryptionError` whose code is
  `unsupported_runtime`; the message names the keyset, the fingerprint and
  what is missing. A `qf2-priv-` entry in the keyset is still checked for
  form there and held, not used. Check every service that reads a keyset
  before that keyset's values become qf2 (`qfg keyset rotate finish`).
  Rolling such a service back to an SDK or a runtime that cannot read qf2
  fails every value on the keyset.

qf2 needs sdk-ruby with qf2 support (the release after 3.0.0); 3.0.0 skips
a `qf2-priv-` entry with a warning and fails a qf2 value with
`unsupported_version`. Older SDKs do not read secrets. Over the wire, an
older SDK returns the raw `qf1:` string as the value. In datadir mode an older SDK never opens
`secrets/`: a key that exists only there is missing (your default applies),
and a key that still has a copy in `configs/` serves that old copy. Upgrade
every backend service that reads a secret, in either mode, before you create
or migrate it.

## Environment variables

| Variable                    | Purpose                                                                                  |
|-----------------------------|------------------------------------------------------------------------------------------|
| `QUONFIG_KEYSET*`           | Private keys of a secrets keyset (`qf1-priv-...` and `qf2-priv-...`, comma-separated), read only when a secret on that keyset is read. See [Secrets](#secrets). |
| `QUONFIG_BACKEND_SDK_KEY`   | SDK key used to authenticate against the Quonfig API. Used when `sdk_key:` is omitted.   |
| `QUONFIG_DIR`               | Path to a workspace directory. When set, the SDK runs in datadir/offline mode.           |
| `QUONFIG_ENVIRONMENT`       | Environment name (`production`, `staging`, `development`) evaluated in datadir mode.     |
| `QUONFIG_DEV_CONTEXT`       | `false` turns off the developer context (`quonfig-user.email` from `qfg login`). An explicit `enable_quonfig_user_context:` wins. See [Developer context](#developer-context-on-by-default). |
| `QUONFIG_DOMAIN`            | Base domain used to derive api, sse, and telemetry URLs. Defaults to `quonfig.com`. Set to `quonfig-staging.com` to point at staging. Explicit `api_urls:` / `telemetry_url:` kwargs override this. |

## Startup failure (`on_init_failure`)

`Client.new` fetches config from both delivery legs (primary, then the
secondary in parallel) and retries through blips with a jittered backoff
(0.5s, 1s, 2s ... capped at 30s) for up to `init_timeout_ms` (default 10s).
A healthy boot logs nothing above DEBUG. If no config has loaded by then,
`on_init_failure` decides:

| Value | At `init_timeout_ms` | Every leg rejects the SDK key (401/403/404/410) |
|---|---|---|
| `:fail` (default) | Raises `Quonfig::Errors::InitializationError` (`reason` `:unavailable`), or its subclass `InitializationTimeoutError` (`reason` `:timeout`) when an attempt was still in flight. No client is returned, so your orchestrator's restart is the retry. | Raises at once (`reason` `:unauthorized`). |
| `:wait` | Keeps blocking and retrying, with no upper bound, logging a WARN every 30s. | Logs an ERROR and keeps retrying. |
| `:continue` | Returns a client with no config: getters return your default (and `get_or_raise` raises `MissingDefaultError`). It keeps retrying in the background and serves live config as soon as it lands. | Returns at once. |

```ruby
begin
  client = Quonfig::Client.new(sdk_key: key, on_init_failure: :fail, init_timeout_ms: 10_000)
rescue Quonfig::Errors::InitializationError => e
  e.reason # => :unavailable, :unauthorized or :timeout
  e.errors # => "primary=primary.quonfig.com:443: ...; secondary=secondary.quonfig.com:443: ..."
  raise
end
```

`init_timeout_ms` <= 0 runs exactly one fetch attempt and lets it finish (it
is bounded by the per-leg fetch timeouts), then applies `on_init_failure` as
in the table: `:fail` raises, `:continue` starts on code defaults and keeps
retrying, `:wait` keeps retrying. It never means "no deadline".

Init log lines and `InitializationError#message` / `#errors` name delivery
hosts (`host:port`) and HTTP statuses only, never URL credentials
(`user:pass@`) or upstream response bodies.

Readiness: `client.ready?` is true once config has loaded, and
`client.wait_for_ready(timeout_ms: nil)` blocks until it has (true) or the
timeout runs out (false). Under `:wait`, point your readiness probe at
`ready?`. `:raise` and `:return` are the deprecated spellings of `:fail` and
`:continue`; they still work and log a one-time WARN.

### Forking servers (Puma, Sidekiq)

A forked worker (Puma cluster or phased restart, Unicorn, Sidekiq, Resque)
never serves the parent's config: it rebuilds its own snapshot on first use and
applies the same `on_init_failure` mode as a fresh boot (see
[Rails integration](#rails-integration)). If delivery is unreachable when a
worker is recycled:

- `:fail` (default): the worker's first lookup raises
  `Quonfig::Errors::InitializationError`, and later lookups keep raising until
  delivery heals.
- `:wait`: the worker's first request blocks until delivery is back.
- `:continue`: the worker serves code defaults until it heals. Apps that
  recycle workers often (frequent phased restarts, a fork per job) should use
  this and keep their defaults safe.

Details: [Startup failure: forked workers](https://docs.quonfig.com/docs/explanations/architecture/startup-failure#forked-workers-and-worker-recycling).

## Constructor options

```ruby
Quonfig::Client.new(
  sdk_key:                   '...',                          # required unless QUONFIG_BACKEND_SDK_KEY is set
  api_urls:                  ['https://primary.quonfig.com', 'https://secondary.quonfig.com'],
  telemetry_url:             'https://telemetry.quonfig.com',
  enable_sse:                true,
  fallback_poll_enabled:     true,
  fallback_poll_interval_ms: 60_000,
  init_timeout_ms:           10_000,
  on_init_failure:           :fail,
  on_no_default:             :raise,
  global_context:            {},
  datadir:                   '/path/to/workspace',
  environment:               'production',
  data_dir_auto_reload:             false,
  data_dir_auto_reload_debounce_ms: 200
)
```

| Option            | Type                       | Default                                                             | Description                                                                                       |
|-------------------|----------------------------|---------------------------------------------------------------------|---------------------------------------------------------------------------------------------------|
| `sdk_key`         | `String`                   | `ENV['QUONFIG_BACKEND_SDK_KEY']`                                    | SDK key for API authentication.                                                                   |
| `api_urls`        | `Array<String>`            | `["https://primary.${QUONFIG_DOMAIN}", "https://secondary.${QUONFIG_DOMAIN}"]` | Ordered list of API base URLs to try. SSE stream URLs are derived by prepending `stream.` to each hostname. Defaults derive from `QUONFIG_DOMAIN` (default `quonfig.com`). |
| `telemetry_url`   | `String`                   | `https://telemetry.${QUONFIG_DOMAIN}`                                          | Base URL for the telemetry service. Default derives from `QUONFIG_DOMAIN`.                        |
| `enable_sse`              | `Boolean`                  | `true`                                                              | Receive real-time updates over Server-Sent Events.                                                |
| `fallback_poll_enabled`   | `Boolean`                  | `true`                                                              | Engage HTTP polling as a fallback when SSE is unavailable for >= 2x `fallback_poll_interval_ms`. Deprecated alias: `enable_polling`. |
| `fallback_poll_interval_ms` | `Integer` (ms)           | `60_000`                                                            | Interval between fallback HTTP polls, in milliseconds. Deprecated alias: `poll_interval` (seconds, multiplied by 1000 internally). |
| `init_timeout_ms` | `Integer` (ms)             | `10_000`                                                            | Maximum time to wait for the initial config load, in milliseconds. `<= 0` runs exactly one attempt, then applies `on_init_failure`. Deprecated alias: `initialization_timeout_sec` (seconds, multiplied by 1000 internally). |
| `on_init_failure` | `Symbol`                   | `:fail`                                                             | What `Client.new` does when no config has loaded by `init_timeout_ms`: `:fail`, `:wait` or `:continue`. See [Startup failure](#startup-failure-on_init_failure). Deprecated aliases: `:raise` (= `:fail`), `:return` (= `:continue`). |
| `on_no_default`   | `Symbol`                   | `:raise`                                                            | Behavior when a key has no value and no default: `:raise` (raise `Quonfig::Errors::MissingDefaultError`) or `:return_nil`. |
| `global_context`  | `Hash`                     | `{}`                                                                | Context applied to every evaluation.                                                              |
| `enable_quonfig_user_context` | `Boolean` or `nil`  | `nil` (on, unless `QUONFIG_DEV_CONTEXT=false`)                      | Add the `qfg login` email as `quonfig-user.email`. See [Developer context](#developer-context-on-by-default). |
| `datadir`         | `String`                   | `ENV['QUONFIG_DIR']`                                                | Path to a local workspace. When set, the SDK runs offline from disk.                              |
| `environment`     | `String`                   | `ENV['QUONFIG_ENVIRONMENT']`                                        | Environment to evaluate in datadir mode. Required when `datadir` is set.                          |
| `data_dir_auto_reload`              | `Boolean`         | `false`                                                             | Datadir mode only. When `true`, the SDK watches the datadir and re-reads the envelope when files change. See [Datadir mode: auto-reload on file changes](#datadir-mode-auto-reload-on-file-changes). |
| `data_dir_auto_reload_debounce_ms`  | `Integer` (ms)    | `200`                                                               | Debounce window for the auto-reload watcher — events arriving inside the window are coalesced into a single re-read. Ignored when `data_dir_auto_reload` is `false`. |
| `logger`          | Logger-like object         | `nil`                                                               | Optional host-app logger (e.g. `Rails.logger`). Must respond to `debug`/`info`/`warn`/`error`. When set, all SDK warnings/errors flow through this logger instead of the default stderr / SemanticLogger backend. |
| `collect_evaluation_summaries`      | `Boolean`         | `true`                                                              | Send per-flag evaluation counts. See [Telemetry](#telemetry). |
| `collect_max_evaluation_summaries`  | `Integer`         | `10_000`                                                            | Distinct flags/configs counted per telemetry window; a key already seen keeps counting at the cap. |
| `context_upload_mode`               | `Symbol`          | `:periodic_example`                                                 | `:periodic_example` (context shapes + example contexts), `:shapes_only`, or `:none`. |
| `context_max_size`                  | `Integer`         | `10_000`                                                            | Context-shape fields, and separately example contexts, kept per telemetry window. |
| `collect_sync_interval`             | `Numeric` (s)     | `60`                                                                | Seconds between telemetry POSTs. |
| `telemetry_timeout_ms`              | `Integer` (ms)    | `15_000`                                                            | Overall deadline for one telemetry POST. |
| `telemetry_connect_timeout_ms`      | `Integer` (ms)    | `5_000`                                                             | TCP connect + TLS deadline for one telemetry POST. |
| `telemetry_max_retained_batches`    | `Integer`         | `5`                                                                 | Failed telemetry batches kept for resend. |
| `telemetry_max_retained_bytes`      | `Integer`         | `2_097_152`                                                         | Byte cap (2MB) on kept batches; a single batch larger than this is sent once and never kept. |
| `telemetry_max_retained_age_ms`     | `Integer` (ms)    | `300_000`                                                           | A kept batch older than this is discarded. |

## Failover & `QUONFIG_DOMAIN`

By default the SDK derives every hostname from `QUONFIG_DOMAIN` (default
`quonfig.com`):

| Role                     | URL                                     |
|--------------------------|-----------------------------------------|
| Config fetch (primary)   | `https://primary.quonfig.com`           |
| SSE stream (primary)     | `https://stream.primary.quonfig.com`    |
| Config fetch (secondary) | `https://secondary.quonfig.com`         |
| SSE stream (secondary)   | `https://stream.secondary.quonfig.com`  |
| Telemetry                | `https://telemetry.quonfig.com`         |

Set `QUONFIG_DOMAIN` to move all of them together (e.g.
`QUONFIG_DOMAIN=quonfig-staging.com`). **Automatic failover and hedging between
the primary and the secondary are on by default** — the secondary runs on
separate infrastructure, and the HTTP config-fetch fails over to it if the
primary is unreachable and hedges to it if the primary is slow.

`api_urls:` replaces the derived list wholesale. To keep automatic failover
with custom URLs, **pass both a primary and a secondary URL**:

```ruby
Quonfig::Client.new(
  sdk_key: 'your-sdk-key',
  api_urls: [
    'https://primary.your-proxy.example',
    'https://secondary.your-proxy.example'
  ]
)
```

A single URL disables failover, and the SDK logs a warning at init. See
https://docs.quonfig.com/docs/explanations/architecture/resiliency for the full
model.

## Typed getters

Each typed getter takes a config key plus two optional keyword arguments:
`default:` (returned when the key is missing) and `context:` (a context hash
for this call). On a `BoundClient` (see `with_context` above) the getters take
only `default:`; the context is the bound one.

Upgrading from 1.x? See [UPGRADE to 2.0](CHANGELOG.md#upgrade-to-20).

- **Missing key:** returns `default:` when you pass one. Without a default the
  `on_no_default` option decides: `:raise` (the default) raises
  `Quonfig::Errors::MissingDefaultError`, `:return_nil` returns `nil`.
- **Failed read:** a read that cannot produce a value of the getter's type
  returns `default:` when you pass one and logs one WARN per key (it names the
  key, never the value). Without a default it follows `on_no_default`:
  `:return_nil` returns `nil` (and logs the WARN), `:raise` raises the error:

| Situation | Error raised with no default under `:raise` |
|---|---|
| Value of another type (e.g. `get_bool` on a string config) | `Quonfig::Errors::TypeMismatchError` |
| Malformed stored or ENV_VAR value (an int `"twelve"`, a duration `"30s"`) | `Quonfig::Errors::EnvVarParseError` |
| ENV_VAR not set | `Quonfig::Errors::MissingEnvVarError` |
| Secret cannot be decrypted | `Quonfig::Errors::DecryptionError` |

Strings are never coerced: a stored `"false"` is a string, so `get_bool`
treats it as a type mismatch instead of returning `false`. The only conversions
are between numbers, and only when exact: `get_float` reads an int config
(`30` -> `30.0`), and `get_int` reads a double config holding a whole number
within +/-(2^53-1) (`3.0` -> `3`; `3.9` is a type mismatch, never truncated).
The untyped `get(key, default)` follows the same rule for the failures it can
see (malformed values, ENV_VAR and decryption errors).

`enabled?` never raises. It returns `true` only for a flag that resolves to the
bool `true`, and `false` (with one WARN per key) for a missing key, a flag with
no matching rule, a value that is not a bool (a stored string `"true"`
included) or any resolution error.

A wrong decryption key or an unset ENV_VAR therefore degrades to your defaults
with one WARN per key. If a broken config must stop your service, call the
getter without a `default:` on a client with `on_no_default: :raise` (the
default), or use `get_or_raise`.

| Method                                              | Returns                                   |
|-----------------------------------------------------|-------------------------------------------|
| `get_string(key, default:, context:)`               | `String`                                  |
| `get_int(key, default:, context:)`                  | `Integer`                                 |
| `get_float(key, default:, context:)`                | `Float`                                   |
| `get_bool(key, default:, context:)`                 | `true` or `false`                         |
| `get_string_list(key, default:, context:)`          | `Array<String>`                           |
| `get_duration(key, default:, context:)`             | `Integer` (milliseconds)                  |
| `get_json(key, default:, context:)`                 | `Hash`, `Array`, or a scalar              |
| `enabled?(feature_name, context = nil)`             | `true` or `false`; never raises           |

`get_duration` returns integer milliseconds (`PT1.5S` is `1500`). A duration
value that is not valid ISO-8601 is a malformed value (see above).

Example:

```ruby
client.get_string('app.display-name')
client.get_int('rate-limit', default: 100, context: { user: { key: 'user-123' } })
client.get_float('pricing.multiplier', default: 1.0)
client.get_bool('flags.new-checkout', default: false)
client.get_string_list('allowed-regions', default: [])
client.get_duration('request-timeout', default: 5_000) # milliseconds
client.get_json('homepage.layout', default: {})
client.enabled?('beta-feature', user: { key: 'user-123' })
```

`get_or_raise(key, default:, context:)` returns the value like `get` (untyped),
but a missing key without a `default:` always raises
`Quonfig::Errors::MissingDefaultError` (whatever `on_no_default` is set to),
and an unset or malformed ENV_VAR value, a malformed stored value, or a
decryption failure raises its error even when you pass a `default:` (the
default only covers a missing key). For a typed read that raises, call the
typed getter with no `default:` under `on_no_default: :raise`.

The `*_details` getters (`get_int_details(key, context:)` and so on) never
raise. They return `Quonfig::EvaluationDetails`; a value of another type is
`reason: "ERROR"` with `error_code: "TYPE_MISMATCH"`, and a value that cannot
be parsed as its declared type (a malformed ENV_VAR value, or a malformed
stored int, double or duration) is `reason: "ERROR"` with
`error_code: "PARSE_ERROR"`.
`get_duration_details` carries the duration in integer milliseconds.

To read a value without a type, use `evaluate_details(key, context:)`. It
returns the value as stored, with `value_type` naming its type, and the same
`reason`, `variant` and `flag_metadata` as the typed details getters. A
duration comes back as its ISO 8601 text:

```ruby
details = client.evaluate_details('http.timeout', context: { user: { key: 'u1' } })
details.value       # => "PT90S"
details.value_type  # => "duration"
details.reason      # => "STATIC"
```

It does no type check and never raises; a missing key is `reason: "ERROR"`
with `error_code: "FLAG_NOT_FOUND"`.

## Dynamic log levels (SemanticLogger)

Quonfig can drive per-class log levels at runtime. Set config keys like
`log-levels.my_app.foo.bar` to one of `trace`, `debug`, `info`, `warn`, `error`,
`fatal` and wire the filter into SemanticLogger:

```ruby
require 'quonfig'
require 'semantic_logger'

client = Quonfig::Client.new(sdk_key: ENV['QUONFIG_BACKEND_SDK_KEY'])
SemanticLogger.add_appender(io: $stdout, filter: client.semantic_logger_filter)
```

Lookup is exact-match only: logger name `MyApp::Foo::Bar` normalizes to
`log-levels.my_app.foo.bar`. If no key is set the log is allowed through and
SemanticLogger's static level decides. There is no hierarchy walk — a value on
`log-levels.my_app` does not affect `log-levels.my_app.foo.bar`.

Pass `key_prefix:` to use a prefix other than `log-levels.`:

```ruby
client.semantic_logger_filter(key_prefix: 'debug.')
```

## Dynamic log levels with stdlib Logger

If you use Ruby's built-in `::Logger` instead of SemanticLogger, wire the
formatter returned by `client.stdlib_formatter` into your logger:

```ruby
require 'quonfig'
require 'logger'

client = Quonfig::Client.new(
  sdk_key:    ENV['QUONFIG_BACKEND_SDK_KEY'],
  logger_key: 'log-level.my-app'
)

logger = ::Logger.new($stdout)
logger.level = ::Logger::DEBUG
logger.formatter = client.stdlib_formatter(logger_name: 'MyApp::Services::Auth')
```

The formatter asks the client `should_log?(logger_path:, desired_level:)`
for every call; lines below the configured level return an empty string
(which `::Logger` writes as zero bytes, suppressing the line). `logger_name`
is passed to Quonfig verbatim under `quonfig-sdk-logging.key` so a single
`log-level.my-app` config can drive per-class overrides via rules like
`PROP_STARTS_WITH_ONE_OF "MyApp::Services::"`.

Omit `logger_name:` to have the formatter fall through to the Logger's
`progname` at call time:

```ruby
logger.formatter = client.stdlib_formatter
logger.progname  = 'MyApp::Services::Auth'
```

If both are supplied, the explicit `logger_name:` wins.

## Rails integration

The SDK runs a background SSE thread (and optional polling thread). Ruby
threads do not survive `fork(2)`, so a child process inherits references to
threads that no longer exist and silently stops receiving live updates.

**On Ruby 3.1+ the SDK installs a `Process._fork` hook at load time** that
handles this for you. It covers any `Process.fork` / `Kernel#fork` path —
Puma's clustered mode, Unicorn, Spring, Resque, a `fork { ... }` inside a
Sidekiq job, and the `parallel` gem. **No customer wiring is required.**

**The hook is child-only. A fork never touches the process that forked.**
The parent keeps its SSE stream, its poller, its telemetry reporter, and its
live config straight through any number of forks — so a long-lived process
that forks workers *and keeps evaluating* (a Sidekiq process using the
`parallel` gem, a rake task that calls `fork`) stays current.
In the child, the SDK drops the inherited references without touching the
objects — it never closes the inherited socket, because `fork(2)` duplicates
the file descriptor and closing the child's copy of a TLS connection would
tear down the stream the **parent** is still using.

> **Upgrading from 1.3.0 or earlier:** if you added a manual
> `Quonfig.instance.after_fork_in_child` call **in the parent** as a
> workaround for the parent going dark, remove it. As of 1.4.0 that call is a
> no-op in the process that owns the client — the SDK decides that by
> comparing the current pid against the one it stamped when the client was
> built, so it is exact whether or not the parent has any threads running. It
> will not hurt you, but it is no longer doing anything, and the parent needs
> no call.

**After a fork, the child re-initializes on its first use of the client,
exactly like a newly constructed client — including its `on_init_failure`
policy: it fetches its own config and starts its own threads. It does not
evaluate from the parent's snapshot.** The hook itself does no I/O — it drops
what the child inherited and arms the re-initialization. So the first call in
a forked child pays one fetch, and a child that never uses the client costs
nothing: no fetch, no stream, no thread, no telemetry.

Caveats:

- Ruby 3.0 has no hookable choke point — fall back to manual wiring (below).
- `system("fork-and-exec ...")` and `Process.spawn` are not covered (they do
  not go through `Process._fork`), but those execute a new program, so the
  in-process SSE state is moot.
- The first lookup in a forked child **blocks** on that child's own config
  fetch, under the same `init_timeout_ms` and `on_init_failure` options a
  fresh client uses. **The default is `on_init_failure: :fail`**, so if the
  child's fetch fails against every `api_urls` leg (primary and secondary
  both unreachable) the failure **raises out of that first lookup**, exactly
  as `Client.new` would at boot, and later lookups keep raising — without
  re-fetching — until the update channel lands an envelope, at which point
  the client serves config normally again. On 1.3.0 and earlier a child in
  that situation silently served the parent's snapshot instead. If you would
  rather a forked child serve defaults through an outage, set
  `on_init_failure: :continue`: a failed fetch then logs one line and the child
  serves defaults until its stream or poller lands the first envelope.
- **Other threads wait.** Every thread that reaches the client while that
  first fetch is in flight blocks on it and then sees the fetched config. One
  fetch, one stream dial, and one telemetry reporter per child, however many
  threads race the first request.
- **`connection_state` never triggers the re-initialization** — a diagnostic
  must not open a socket. A child that has not used the client yet answers
  `:initializing`, which is exactly what it is; it flips to `:connected`
  after its first use, once the stream delivers its first frame.
- The child's telemetry aggregators start empty. The parent flushes the data
  it collected before the fork; the child reports only its own.
- **Per-job forking pays per job.** A Resque-style worker that forks a child
  per job (or `Parallel.map` with one row per process) pays, in each child
  that touches the client, one config fetch, one SSE dial, and — **when the
  child exits normally** — one telemetry POST at exit. That is the price of
  the child holding its own current config and its own telemetry window, and
  it is deliberate — the delivery service counts each of those connections as
  a real client. A child that never uses the client pays none of it.

  The at-exit drain depends on the child running `at_exit` handlers at all.
  `Parallel` children do. **Resque children call `exit!` by default**, which
  skips every `at_exit` handler — so there is no drain and no telemetry POST
  unless you set `RUN_AT_EXIT_HOOKS=1`. Nothing else about the child changes;
  it just never flushes the evaluations it collected.
- In datadir mode a child whose workspace fails to load never dials the
  network: it logs the failure and, if `data_dir_auto_reload` is on, watches
  for a repaired workspace; otherwise the next use retries the load.
- **A child forked from inside an `on_update` callback must exit.**
  `on_update` runs on the SDK's SSE reader thread, so a child created with
  non-block `fork` (no block) from inside that callback must `exit!` (or
  `exec`) rather than return from the callback — a child that returns lets the
  inherited reader thread resume on the parent's socket, where it consumes
  frames the parent never sees. Block-form `fork { ... }` and any child that
  exits are unaffected.

### Puma (clustered mode)

With the automatic fork hook, the typical Puma config needs **no Quonfig
lifecycle wiring** — initialize in your Rails initializer and let the hook
handle the rest:

```ruby
# config/initializers/quonfig.rb
Quonfig.init(Quonfig::Options.new(sdk_key: ENV.fetch('QUONFIG_BACKEND_SDK_KEY')))
```

If you use SemanticLogger you still need to reopen it in each worker — but
`Quonfig.fork` is not needed in that block on 3.1+. The SDK has already
handled the fork by the time `on_worker_boot` runs, and since 1.4.0 a
`Quonfig.fork` call in a child the hook has already prepared simply returns
the same client (so a leftover call from older docs is harmless):

```ruby
# config/puma.rb (Ruby 3.1+)
on_worker_boot do
  SemanticLogger.reopen
end
```

If you're on Ruby 3.0 (no `Process._fork`), wire the worker boot hook
manually:

```ruby
# config/puma.rb (Ruby 3.0 only)
on_worker_boot do
  Quonfig.fork          # rebuild a fresh client per worker
  SemanticLogger.reopen # if you use SemanticLogger
end
```

Do **not** add a `before_fork { Quonfig.instance.stop }` — the master's
client does not need to be torn down for the workers to be healthy, and
stopping it means the master stops receiving config.

### Sidekiq

Sidekiq OSS does not fork: it runs jobs on threads inside one process, so
`Quonfig.init` in your initializer is all you need on any Ruby version.

Some jobs *do* fork — the `parallel` gem, an explicit `fork { ... }`, or
Sidekiq Enterprise's swarm mode. On Ruby 3.1+ those are covered
automatically, with nothing to call, and (since 1.4.0) the Sidekiq process
itself keeps streaming config the whole time.

Ruby 3.0 is end-of-life and has no `Process._fork` hook. The `parallel` gem
has no per-worker boot hook to wire a rebuild into either — `Parallel.each`
just runs your block in each child, once per row — so calling `Quonfig.fork`
at the top of the block builds a **new client per row**, each with its own
SSE stream and telemetry reporter. Upgrade to 3.1+ if you can. If you must
stay on 3.0, rebuild once per child process by memoizing on the pid:

```ruby
# Ruby 3.0 only — one rebuild per child process, not one per row.
Parallel.each(batch, in_processes: 4) do |row|
  Quonfig.fork if $quonfig_pid != Process.pid
  $quonfig_pid = Process.pid
  # ...
end
```

### Spring / Bootsnap preloaders

Spring forks the preloader for each command. On Ruby 3.1+ the automatic hook
already rebuilds the client in each spawned command, and the preloader itself
keeps streaming. On Ruby 3.0, either:

1. **Recommended:** initialize lazily — wrap `Quonfig.init` so it only runs
   the first time `Quonfig.instance` is called from a non-preloader process.
2. **Or:** call `Quonfig.fork` from a `Spring.after_fork` hook.

```ruby
# config/spring.rb (Ruby 3.0 only)
Spring.after_fork do
  Quonfig.fork if defined?(Quonfig) && Quonfig.instance_variable_get(:@singleton)
end
```

### Code reloading (Zeitwerk, development mode)

`Quonfig::Client` is a long-lived object — keep it out of `app/` (where
Zeitwerk reloads classes on every request) and pin it to a constant set in a
Rails initializer. The client itself is reload-safe because it does not
reference any application classes; the failure mode to avoid is *creating a
new client per request*, which leaks SSE threads and quickly exhausts file
descriptors.

```ruby
# config/initializers/quonfig.rb
# Quonfig.init is idempotent — a second call warns and returns the existing
# singleton — so it's safe to wrap in to_prepare for reload-friendliness.
Rails.application.config.to_prepare do
  Quonfig.init(Quonfig::Options.new(sdk_key: ENV.fetch('QUONFIG_BACKEND_SDK_KEY')))
end
```

## Thread safety

`Quonfig::Client` is safe to share across threads. Reads (`get`, `enabled?`,
`get_*`) and SSE-driven writes to the underlying `ConfigStore` use
`Concurrent::Map` for per-key atomicity. Eventual consistency across an
envelope is intentional: a reader concurrent with envelope application may
observe the new value for some keys and the old value for others, then
converge once the envelope finishes applying.

Forking is handled for you on Ruby 3.1+: the child rebuilds automatically and
the parent is left running (see [Rails integration](#rails-integration)). On
Ruby 3.0, `Quonfig.fork` is the way to "carry" a client into a child — do not
reuse the parent's client object in a child process without it.

## Diagnostic health signals

`Quonfig::Client` exposes two read-only getters for monitoring SDK liveness:

- `client.last_successful_refresh` — a `Time` (UTC) marking the most recent
  envelope install (any source: datadir, initial HTTP fetch, SSE, or fallback
  polling). Returns `nil` before the first install. Preserved across `stop`.
- `client.connection_state` — a `Symbol` describing the aggregate state:
  `:initializing`, `:connected`, `:disconnected`, or `:falling_back`. With
  SSE on, the client reads `:initializing` until the stream delivers its
  first frame, even after the initial fetch has installed config.
- `client.callback_errors_total(callback: 'on_config_update')` — how many
  times your `on_update` block raised. The SDK catches the error, logs it at
  ERROR with its stack, and keeps delivering updates; a raise is not a worker
  restart.

> Do not wire `last_successful_refresh` or `connection_state` directly into a Kubernetes liveness probe. These signals are diagnostic, not pass/fail. A liveness probe based on SDK freshness will amplify transient network blips into restart cascades.

Compose your own threshold from the two getters if you need a dashboard signal
— but route alerts through a metrics pipeline, not a probe that restarts the
process.

There is intentionally no `client.healthy?` primitive.

### A rejected SDK key

When a whole config fetch cycle is rejected (no 200 or 304 on any leg, and a
401, 403, 404 or 410 on the primary), the SDK key is invalid or revoked. The
SDK logs one ERROR naming the status and host, stops streaming and polling,
and retries with one fetch every 150-300 seconds for as long as the process
runs. The first accepted fetch installs the config, logs one INFO, and resumes
streaming and polling on its own; you do not need to rebuild the client. While
this lasts `client.connection_state` is `:disconnected` and
`client.terminal_failure?` is `true`. A rejection on the stream alone never
does this: the SDK keeps reconnecting and its fallback poller decides.

## Telemetry

With an SDK key the client sends usage telemetry to `telemetry_url` so the
Quonfig dashboard can show which flags and configs are evaluated and with what
contexts. Telemetry never affects flag evaluation: every failure below is
contained in the background reporter thread.

**What is sent.** Evaluation summaries (per flag/config: counts per rule and
value), context shapes (context field names and types), example contexts (up to
one per context key per hour) and failover counters. Opt out with
`collect_evaluation_summaries: false` and `context_upload_mode: :shapes_only`
(no example contexts) or `:none` (no context data). With both off, no reporter
runs.

**How it is sent.**

- One POST every `collect_sync_interval` seconds (60), with at most one POST in
  flight. A tick that fires while a POST is still out is skipped and its data
  rolls into the next window.
- Each POST has an overall deadline of `telemetry_timeout_ms` (15s) and a
  connect + TLS deadline of `telemetry_connect_timeout_ms` (5s).
- When a POST fails (timeout, network error, 408, 429 or 5xx), the serialized
  batch is kept byte-for-byte and resent unchanged, never merged with newer
  data, so the server can recognize a resend of a batch that did land. Up to 5
  batches / 2MB are kept for up to 5 minutes; beyond that the oldest is
  dropped. A single batch larger than 2MB is sent once and never kept: if that
  one POST fails, the batch is dropped. Large batches come from example
  contexts; `context_upload_mode: :shapes_only` or a lower `context_max_size`
  keeps batches small.
- Resends happen no sooner than 30s after a failure and after any
  `Retry-After` (honored up to 10 minutes), oldest first, then the current
  window.
- A 401, 403 or 404 means the SDK key or `telemetry_url` is wrong: the SDK logs
  one error and disables telemetry for the rest of the process. Any other 4xx
  drops that one batch with an error (the server rejected the payload) and
  telemetry continues.

**Logging.** A failed POST logs at debug only. The first batch actually dropped
logs one warning with the last POST result and queue depth; further drops log
at debug with a summary warning at most every 10 minutes; the first success
after failures logs one info line. The SDK's default logger prints warnings and
errors only; pass `logger:` to receive the debug and info lines.

**Shutdown.** `stop` (and the `at_exit` hook the reporter registers) sends the
current window once with a 5s deadline, does not resend kept batches, and never
blocks process exit longer than that.

**Memory.** Everything is bounded: at most 10,000 evaluation-summary keys,
10,000 context-shape fields and 10,000 example contexts per window (keys
already seen keep counting at the cap), a 100,000-entry example-context
rate-limit map, and the 2MB retained queue.

## Documentation

Full documentation, including SPEC, SDK reference, and operational guides, is
available at [https://quonfig.com/docs](https://quonfig.com/docs).

## License

MIT
