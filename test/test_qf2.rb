# frozen_string_literal: true

require 'test_helper'
require 'json'
require 'digest'
require 'minitest/mock'
require 'openssl'

# qf2 reader known-answer tests (qfg-71so0.6), driven by the qf2 spec's
# vectors file (project/plans/secrets-qf2-spec.md section 14) as
# integration-test-data carries it (tests/secrets/qf2-vectors.json). No key
# material is copied into this repo.
#
# Reader-relevant groups: xwingChecks (X-Wing alone), keysets[],
# positive[] (decrypt and every intermediate reachable from the reader side),
# decryptOnly[], negative[] (exact class), privateKeyEntry and envValue
# keyEntryCases[]. publicKeyEntry cases and writerCases[] are writer and
# qfg-verify rules; this SDK never encrypts (as for qf1).
#
# A harness must dispatch on the prefix: two cases in this file are qf1
# strings. Quonfig::Secrets.decrypt is that dispatcher.
#
# Everything that needs X-Wing skips on a runtime without it, unless
# QUONFIG_REQUIRE_XWING is set (Qf2Vectors.require_xwing!). The
# unsupported_runtime tests force the probe to say no and run everywhere.
class TestQf2 < Minitest::Test
  Qf1 = Quonfig::Qf1
  Qf2 = Quonfig::Qf2
  Secrets = Quonfig::Secrets
  BASE = ("\x09".b + ("\x00".b * 31)).freeze

  def self.vectors
    Qf2Vectors.load
  end

  def vectors
    self.class.vectors
  end

  def setup
    super
    Qf1.clear_keyset_cache!
  end

  def teardown
    Qf1.clear_keyset_cache!
    super
  end

  def xwing!
    Qf2Vectors.require_xwing!(self)
  end

  # Runs the block with the shared keyset warnings captured instead of logged.
  def quietly(warns = [], &block)
    Qf1::LOG.stub(:warn, ->(msg = nil, &_) { warns << msg.to_s }, &block)
  end

  # Runs the block as a runtime without X-Wing (qf2 spec 9.4). The keyset
  # cache is cleared on both sides: a parse made with the other answer must
  # not be reused.
  def without_xwing(&block)
    Qf1.clear_keyset_cache!
    Qf2.stub(:xwing_supported?, false, &block)
  ensure
    Qf1.clear_keyset_cache!
  end

  def hex(str)
    [str].pack('H*')
  end

  def to_hex(bytes)
    bytes.unpack1('H*')
  end

  def keyset_vector(name)
    vectors['keysets'].find { |k| k['name'] == name } || raise("no keyset #{name}")
  end

  def case_named(group, name)
    vectors[group].find { |c| c['name'] == name } || raise("no #{group} case #{name}")
  end

  # ---- X-Wing on its own (the draft's three vectors) -------------------------

  def test_xwing_draft_vectors
    xwing!
    checks = vectors['xwingChecks']
    assert_equal 3, checks.size
    checks.each_with_index do |c, i|
      expanded = Qf2.expand_seed(hex(c['seedHex']))
      key = Qf2.expanded_key(expanded)
      assert_equal c['publicKeyHex'], to_hex(key.public_key), "xwingChecks[#{i}] public key"
      ct = hex(c['ciphertextHex'])
      shared = Qf2.decapsulate(key, ct)
      assert_equal c['sharedSecretHex'], to_hex(shared[:shared_secret]), "xwingChecks[#{i}] shared secret"
    end
  end

  def test_constants_match_the_vectors
    c = vectors['constants']
    assert_equal c['hkdfInfoHex'], to_hex(Qf2::HKDF_INFO)
    assert_equal c['okmLength'], Qf1::OKM_LENGTH
    assert_equal c['privateKeyPrefix'], Qf2::PRIVATE_KEY_PREFIX
    assert_equal c['xwingLabelHex'], to_hex(Qf2::XWING_LABEL)
    assert_equal c['publicKeyLength'], Qf2::PUBLIC_KEY_LENGTH
    assert_equal c['kemCiphertextLength'], Qf2::KEM_CIPHERTEXT_LENGTH
    assert_equal c['minPayloadLength'], Qf2::MIN_PAYLOAD
  end

  # ---- keysets[] -------------------------------------------------------------

  def test_keysets_parse_to_their_fingerprints_and_keys
    xwing!
    vectors['keysets'].each do |ks|
      held = Qf1.parse_keyset_env(ks['name'], ks['envValue'])
      assert_equal ks['keys'].map { |k| k['fingerprint'] }.sort, held.keys.sort, ks['name']
      ks['keys'].each do |k|
        key = held.fetch(k['fingerprint'])
        assert_equal k['version'], key.format, k['label']
        assert_equal k['publicKeyHex'], to_hex(key.public_key), k['label']
        assert_equal k['fingerprint'], Qf1.fingerprint(key.public_key), k['label']
        if k['version'] == 'qf2'
          seed = Qf2.parse_private_key_entry(k['privateKeyEntry'])
          assert_equal k['privateKeyHex'], to_hex(seed), k['label']
          assert_equal k['expandedSeedHex'], to_hex(Qf2.expand_seed(seed)), k['label']
        else
          assert_equal k['privateKeyHex'], to_hex(Qf1.parse_private_key_entry(k['privateKeyEntry'])), k['label']
        end
      end
    end
  end

  # ---- positive[] ------------------------------------------------------------

  def test_positive_cases_decrypt
    xwing!
    env = vectors['positiveEnv']
    assert_equal 7, vectors['positive'].size
    vectors['positive'].each do |p|
      plaintext = Secrets.decrypt(p['ciphertext'], env)
      assert_equal p['plaintext'], plaintext, p['name']
      assert_equal Encoding::UTF_8, plaintext.encoding, p['name']
      assert plaintext.valid_encoding?, p['name']
      assert_equal p['plaintextHex'], to_hex(plaintext.b), p['name']
    end
  end

  # Every intermediate of qf2 spec 5 the reader side can reach: the
  # derandomized encapsulation (eseedHex) is writer-only, so the X-Wing
  # ciphertext is taken from the vector and decapsulated.
  def test_positive_cases_reproduce_every_intermediate
    xwing!
    vectors['positive'].each do |p|
      name = p['name']
      seed = Qf2.parse_private_key_entry(p['recipientPrivateKeyEntry'])
      key = Qf2.expanded_key(Qf2.expand_seed(seed))
      pub = hex(p['recipientPublicKeyHex'])
      assert_equal p['recipientPublicKeyHex'], to_hex(key.public_key), name
      assert_equal p['fingerprint'], Qf1.fingerprint(pub), name

      parsed = Qf2.parse(p['ciphertext'])
      assert_equal p['keyset'], parsed.keyset, name
      assert_equal p['fingerprint'], parsed.fingerprint, name
      assert_equal p['aadAscii'], parsed.aad, name
      assert_equal p['aadHex'], to_hex(parsed.aad), name
      assert_equal p['kemCiphertextHex'], to_hex(parsed.kem_ciphertext), name
      assert_equal p['ciphertextAndTagHex'], to_hex(parsed.ciphertext_and_tag), name
      assert_equal p['payloadSha256Hex'], to_hex(Digest::SHA256.digest(parsed.kem_ciphertext + parsed.ciphertext_and_tag)), name

      shared = Qf2.decapsulate(key, parsed.kem_ciphertext)
      assert_equal p['mlkemSharedSecretHex'], to_hex(shared[:mlkem_shared_secret]), name
      assert_equal p['x25519SharedSecretHex'], to_hex(shared[:x25519_shared_secret]), name
      assert_equal p['sharedSecretHex'], to_hex(shared[:shared_secret]), name

      derived = Qf1.derive(shared[:shared_secret], parsed.kem_ciphertext, pub, info: Qf2::HKDF_INFO)
      assert_equal p['hkdfSaltSha256Hex'], to_hex(Digest::SHA256.digest(derived[:salt])), name
      assert_equal p['hkdfInfoHex'], to_hex(Qf2::HKDF_INFO), name
      assert_equal p['prkHex'], to_hex(derived[:prk]), name
      assert_equal p['okmHex'], to_hex(derived[:okm]), name
      assert_equal p['aesKeyHex'], to_hex(derived[:key]), name
      assert_equal p['nonceHex'], to_hex(derived[:nonce]), name

      # Seal with the derived key and nonce: byte for byte the vector's C || T.
      cipher = OpenSSL::Cipher.new('aes-256-gcm').encrypt
      cipher.key = derived[:key]
      cipher.iv = derived[:nonce]
      cipher.auth_data = parsed.aad
      pt = hex(p['plaintextHex'])
      sealed = (pt.empty? ? ''.b : cipher.update(pt)) + cipher.final + cipher.auth_tag
      assert_equal p['ciphertextAndTagHex'], to_hex(sealed), name
      assert_equal p['ciphertext'], "#{parsed.aad}#{Qf1.encode_base64url(parsed.kem_ciphertext + sealed)}", name
    end
  end

  # ---- decryptOnly[] ---------------------------------------------------------

  def test_decrypt_only_cases_decrypt
    xwing!
    assert_equal 4, vectors['decryptOnly'].size
    vectors['decryptOnly'].each do |d|
      plaintext = quietly { Secrets.decrypt(d['ciphertext'], d['env']) }
      assert_equal d['plaintext'], plaintext, d['name']
      assert_equal d['plaintextHex'], to_hex(plaintext.b), d['name']
    end
  end

  # ---- negative[] ------------------------------------------------------------

  def test_every_negative_case_fails_with_its_class
    xwing!
    negatives = vectors['negative']
    assert_equal 25, negatives.size
    negatives.each do |n|
      err = assert_raises(Qf1::Error, n['name']) { quietly { Secrets.decrypt(n['ciphertext'], n['env']) } }
      assert_equal n['expectedError'], err.code, "#{n['name']}: #{err.message}"
      version = n['ciphertext'].start_with?('qf2:') ? 'qf2' : 'qf1'
      assert err.message.start_with?("#{version} #{n['expectedError']}: "), "#{n['name']}: #{err.message}"
    end
  end

  def test_must_reject_cases_never_decrypt
    xwing!
    must = vectors['negative'].select { |n| n['mustReject'] }
    assert_equal 11, must.size
    must.each do |n|
      assert_raises(Qf1::Error, n['name']) { quietly { Secrets.decrypt(n['ciphertext'], n['env']) } }
    end
  end

  # ---- keyEntryCases[] (private entries and env values) ----------------------

  def test_private_key_entry_cases
    cases = vectors['keyEntryCases'].select { |k| k['kind'] == 'privateKeyEntry' }
    assert_equal 4, cases.size
    cases.each do |k|
      if k['expectedHex']
        assert_equal k['expectedHex'], to_hex(Qf2.parse_private_key_entry(k['input'])), k['name']
      else
        err = assert_raises(Qf1::Error, k['name']) { Qf2.parse_private_key_entry(k['input']) }
        assert_equal k['expectedError'], err.code, k['name']
      end
    end
  end

  def test_env_value_cases
    xwing!
    cases = vectors['keyEntryCases'].select { |k| k['kind'] == 'envValue' }
    assert_equal 10, cases.size
    cases.each do |k|
      warns = []
      if k['expectedFingerprints']
        held = quietly(warns) { Qf1.parse_keyset_env(k['keyset'], k['input']) }
        assert_equal k['expectedFingerprints'].sort, held.keys.sort, k['name']
        skipped = k['expectedSkipped'] || []
        if skipped.empty?
          assert_empty warns, k['name']
        else
          assert_equal 1, warns.size, k['name']
          skipped.each { |s| assert_includes warns[0], "entry #{s['position']} (#{s['version']})", k['name'] }
        end
      else
        err = assert_raises(Qf1::Error, k['name']) { quietly { Qf1.parse_keyset_env(k['keyset'], k['input']) } }
        assert_equal k['expectedError'], err.code, k['name']
      end
    end
  end

  # ---- unsupported_runtime: the probe forced to say no (qf2 spec 9.4) --------

  def test_every_qf2_value_is_unsupported_runtime_without_xwing_and_no_env_is_read
    values = vectors['positive'].map { |p| p['ciphertext'] } +
             vectors['decryptOnly'].map { |d| d['ciphertext'] }.select { |c| c.start_with?('qf2:') }
    without_xwing do
      values.each do |value|
        reads = []
        env = Object.new
        env.define_singleton_method(:[]) do |name|
          reads << name
          TestQf2.vectors['positiveEnv'][name]
        end
        err = assert_raises(Qf1::Error) { Secrets.decrypt(value, env) }
        assert_equal 'unsupported_runtime', err.code
        assert_empty reads, 'unsupported_runtime is raised before any env var is read'
        parsed = Qf2.parse(value)
        assert err.message.start_with?('qf2 unsupported_runtime: '), err.message
        assert_includes err.message, parsed.keyset
        assert_includes err.message, parsed.fingerprint
        assert_includes err.message, 'openssl gem 4.1'
        assert_includes err.message, 'OpenSSL 3.5'
        assert_equal parsed.keyset, err.keyset
        assert_equal parsed.fingerprint, err.fingerprint
      end
    end
  end

  # Parsing (3.5) runs before the probe: a malformed qf2 value is still
  # malformed on a runtime without X-Wing.
  def test_parse_runs_before_the_runtime_check
    without_xwing do
      %w[payload-one-byte-short kem-ct-top-bit-set fingerprint-uppercase version-qf3].each do |name|
        n = case_named('negative', name)
        err = assert_raises(Qf1::Error, name) { Secrets.decrypt(n['ciphertext'], n['env']) }
        assert_equal n['expectedError'], err.code, name
      end
    end
  end

  # Held, not usable (qf2 spec 6.2): a well-formed qf2-priv- entry is kept
  # out of the map and out of the collision check, with no warning, and qf1
  # values on that keyset decrypt.
  def test_qf2_entry_is_held_not_usable_without_xwing
    d = case_named('decryptOnly', 'qf1-value-in-mixed-keyset')
    mixed = keyset_vector('QUONFIG_KEYSET_TEST_MIXED')
    without_xwing do
      warns = []
      assert_equal d['plaintext'], quietly(warns) { Secrets.decrypt(d['ciphertext'], d['env']) }
      assert_empty warns
      held = quietly(warns) { Qf1.parse_keyset_env(mixed['name'], mixed['envValue']) }
      assert_equal ['b3f48931'], held.keys
      assert_empty warns

      collision = vectors['keyEntryCases'].find { |k| k['name'] == 'env-cross-format-collision' }
      qf1_entry = collision['input'].split(',').find { |e| e.start_with?('qf1-priv-') }
      held = Qf1.parse_keyset_env(collision['keyset'], collision['input'])
      assert_equal [Qf1.fingerprint(Qf1.public_key_from_private(Qf1.parse_private_key_entry(qf1_entry)))], held.keys
    end
  end

  # The form of a qf2-priv- entry is still checked without X-Wing.
  def test_bad_qf2_entry_fails_the_keyset_without_xwing
    without_xwing do
      %w[env-qf2-short-body env-qf2-non-canonical-body env-qf2-pub].each do |name|
        k = vectors['keyEntryCases'].find { |c| c['name'] == name }
        err = assert_raises(Qf1::Error, name) { Qf1.parse_keyset_env(k['keyset'], k['input']) }
        assert_equal 'keyset_invalid', err.code, name
      end
      n = case_named('negative', 'keyset-bad-qf2-entry-next-to-good')
      qf1 = Qf1Vectors.load['positive'].find { |p| p['name'] == 'short-ascii' }
      env = { qf1['keyset'] => "#{Qf1Vectors.load['positiveEnv'][qf1['keyset']]},#{n['env'].values.first.split(',').last}" }
      err = assert_raises(Qf1::Error) { Secrets.decrypt(qf1['ciphertext'], env) }
      assert_equal 'keyset_invalid', err.code
    end
  end

  # The probe is real: it answers once per process and, here, matches what
  # the runtime can do.
  def test_probe_matches_the_runtime_primitives
    expected = OpenSSL::PKey::PKey.method_defined?(:decapsulate) && OpenSSL::Digest.method_defined?(:squeeze)
    assert_equal expected, Qf2.xwing_supported?
    assert_same Qf2.xwing_supported?, Qf2.xwing_supported?
  end

  # ---- lookup is by keyset, format and fingerprint ---------------------------

  def test_key_not_held_lists_held_fingerprints_with_their_format
    xwing!
    n = case_named('negative', 'fingerprint-names-a-qf1-key')
    err = assert_raises(Qf1::Error) { Secrets.decrypt(n['ciphertext'], n['env']) }
    assert_equal 'key_not_held', err.code
    assert_includes err.message, 'b3f48931 (qf1)'
    assert_includes err.message, 'b0e76c9b (qf2)'
    assert_equal %w[b0e76c9b b3f48931], err.held

    n = case_named('negative', 'qf1-value-fingerprint-names-a-qf2-key')
    err = assert_raises(Qf1::Error) { Secrets.decrypt(n['ciphertext'], n['env']) }
    assert_equal 'key_not_held', err.code
    assert err.message.start_with?('qf1 key_not_held: '), err.message
    assert_includes err.message, 'b0e76c9b (qf2)'
  end

  # ---- no key bytes leak -----------------------------------------------------

  def test_held_qf2_key_exposes_no_key_bytes
    xwing!
    ks = keyset_vector('QUONFIG_KEYSET_TEST')
    key = Qf1.parse_keyset_env(ks['name'], ks['envValue']).values.first
    %i[private_key seed to_a to_h deconstruct deconstruct_keys members each].each do |m|
      refute_respond_to key, m, m
    end
    refute_kind_of Struct, key
    assert_equal "#<Quonfig::Qf2::HeldKey fingerprint=#{ks['keys'][0]['fingerprint']}>", key.inspect
    assert_equal key.inspect, key.to_s
    assert_equal 'qf2', key.format
  end

  def cache_strings(obj, out = [], seen = {}.compare_by_identity)
    return out if seen[obj]

    seen[obj] = true
    case obj
    when String then out << obj
    when Hash then obj.each { |k, v| cache_strings(k, out, seen) && cache_strings(v, out, seen) }
    when Array then obj.each { |v| cache_strings(v, out, seen) }
    when Struct then obj.to_a.each { |v| cache_strings(v, out, seen) }
    when OpenSSL::PKey::PKey, Mutex then nil
    else obj.instance_variables.each { |iv| cache_strings(obj.instance_variable_get(iv), out, seen) }
    end
    out
  end

  # The keyset cache holds no seed, no expanded seed and no entry text.
  def test_keyset_cache_holds_no_qf2_secrets
    xwing!
    p = case_named('positive', 'mixed-keyset-qf2-key')
    env = vectors['positiveEnv']
    assert_equal p['plaintext'], Secrets.decrypt(p['ciphertext'], env)
    strings = cache_strings(Qf1.instance_variable_get(:@keyset_cache))
    keyset_vector('QUONFIG_KEYSET_TEST_MIXED')['keys'].each do |k|
      forms = [k['privateKeyEntry'], k['privateKeyEntry'].sub(/\Aqf[12]-priv-/, ''), hex(k['privateKeyHex']), k['privateKeyHex']]
      if k['expandedSeedHex']
        expanded = hex(k['expandedSeedHex'])
        forms += [expanded, expanded.byteslice(0, 64), expanded.byteslice(64, 32), k['expandedSeedHex']]
      end
      forms.each { |f| strings.each { |s| refute_includes s.b, f.b, k['label'] } }
    end
  end

  # ---- public surface: a secret through the client ---------------------------

  def secret_config(key, ciphertext)
    {
      'id' => '', 'key' => key, 'type' => 'secret', 'valueType' => 'string', 'sendToClientSdk' => false,
      'default' => { 'rules' => [{ 'criteria' => [{ 'operator' => 'ALWAYS_TRUE' }],
                                   'value' => { 'type' => 'string', 'value' => ciphertext, 'confidential' => true } }] },
      'environment' => nil
    }
  end

  def with_env(vars)
    originals = vars.keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    originals&.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def mixed_client
    qf2 = case_named('positive', 'mixed-keyset-qf2-key')
    qf1 = case_named('decryptOnly', 'qf1-value-in-mixed-keyset')
    store = Quonfig::ConfigStore.new
    store.set('pq.secret', secret_config('pq.secret', qf2['ciphertext']))
    store.set('legacy.secret', secret_config('legacy.secret', qf1['ciphertext']))
    [Quonfig::Client.new(Quonfig::Options.new, store: store), qf2, qf1]
  end

  def test_client_decrypts_qf2_and_qf1_secrets_on_one_keyset
    xwing!
    client, qf2, qf1 = mixed_client
    with_env(vectors['positiveEnv']) do
      assert_equal qf2['plaintext'], client.get_string('pq.secret')
      assert_equal qf1['plaintext'], client.get_string('legacy.secret')
    end
  end

  # qf2 spec 9.3: unsupported_runtime fails one value; qf1 values in the same
  # process keep working.
  def test_client_without_xwing_fails_only_the_qf2_secret
    client, _qf2, qf1 = mixed_client
    with_env(vectors['positiveEnv']) do
      without_xwing do
        assert_equal 'fallback', client.get_string('pq.secret', default: 'fallback')
        err = assert_raises(Quonfig::Errors::DecryptionError) { client.get_or_raise('pq.secret') }
        assert_equal 'unsupported_runtime', err.code
        assert_includes err.message, 'qf2 unsupported_runtime'
        assert_equal qf1['plaintext'], client.get_string('legacy.secret')
      end
    end
    assert_logged([/qf2 unsupported_runtime: value is encrypted to QUONFIG_KEYSET_TEST_MIXED fingerprint b0e76c9b/])
  end
end
