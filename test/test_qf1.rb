# frozen_string_literal: true

require 'test_helper'
require 'json'
require 'minitest/mock'
require 'openssl'

# qf1 reader known-answer tests (qfg-8seuf.11), driven by the spec's vectors
# file (project/plans/secrets-qf1-spec.md section 14) as integration-test-data
# carries it. The file is read from the sibling checkout CI uses; no key
# material is copied into this repo.
#
# Every reader-relevant group is driven: rfcChecks, positive[] (decrypt and
# every intermediate), decryptOnly[], negative[] (exact class, each with its
# own env, any variable not listed unset), privateKeyEntry and envValue
# keyEntryCases[]. publicKeyEntry cases and writerCases[] are writer/verify
# rules this SDK does not implement (it never encrypts).
class TestQf1 < Minitest::Test
  Qf1 = Quonfig::Qf1

  def self.vectors
    Qf1Vectors.load
  end

  def vectors
    self.class.vectors
  end

  def setup
    super
    Qf1.clear_keyset_cache!
  end

  # Runs the block with Qf1's warnings captured instead of logged (a vector
  # that holds a future-version entry warns); returns the block's value.
  def quietly(warns = [], &block)
    Qf1::LOG.stub(:warn, ->(msg = nil, &_) { warns << msg.to_s }, &block)
  end

  def hex(str)
    [str].pack('H*')
  end

  def to_hex(bytes)
    bytes.unpack1('H*')
  end

  # ---- rfcChecks -----------------------------------------------------------

  def test_rfc7748_x25519
    r = vectors['rfcChecks']['rfc7748_6_1']
    base = "\x09".b + ("\x00".b * 31)
    assert_equal r['alicePublicHex'], to_hex(Qf1.x25519(hex(r['alicePrivateHex']), base))
    assert_equal r['bobPublicHex'], to_hex(Qf1.x25519(hex(r['bobPrivateHex']), base))
    assert_equal r['sharedSecretHex'], to_hex(Qf1.x25519(hex(r['alicePrivateHex']), hex(r['bobPublicHex'])))
    assert_equal r['sharedSecretHex'], to_hex(Qf1.x25519(hex(r['bobPrivateHex']), hex(r['alicePublicHex'])))
  end

  def test_rfc5869_hkdf_from_hmac
    r = vectors['rfcChecks']['rfc5869_A_1']
    prk = Qf1.hkdf_extract(hex(r['saltHex']), hex(r['ikmHex']))
    assert_equal r['prkHex'], to_hex(prk)
    assert_equal r['okmHex'], to_hex(Qf1.hkdf_expand(prk, hex(r['infoHex']), r['length']))
  end

  # Cross-check the hand-written HKDF against OpenSSL's where this build has it.
  def test_hkdf_matches_openssl_kdf_where_available
    skip 'OpenSSL::KDF.hkdf not available on this build' unless defined?(OpenSSL::KDF) && OpenSSL::KDF.respond_to?(:hkdf)

    vectors['positive'].each do |p|
      ours = Qf1.hkdf_expand(Qf1.hkdf_extract(hex(p['hkdfSaltHex']), hex(p['sharedSecretHex'])), Qf1::HKDF_INFO, 44)
      theirs = OpenSSL::KDF.hkdf(hex(p['sharedSecretHex']), salt: hex(p['hkdfSaltHex']), info: Qf1::HKDF_INFO,
                                                            length: 44, hash: 'SHA256')
      assert_equal to_hex(theirs), to_hex(ours), p['name']
    end
  end

  def test_constants_match_the_vectors
    c = vectors['constants']
    assert_equal c['hkdfInfoHex'], to_hex(Qf1::HKDF_INFO)
    assert_equal c['okmLength'], Qf1::OKM_LENGTH
    assert_equal c['privateKeyPrefix'], Qf1::PRIVATE_KEY_PREFIX
  end

  # ---- keysets[] -------------------------------------------------------------

  def test_keysets_parse_to_their_fingerprints
    vectors['keysets'].each do |ks|
      held = Qf1.parse_keyset_env(ks['name'], ks['envValue'])
      assert_equal ks['keys'].map { |k| k['fingerprint'] }.sort, held.keys.sort, ks['name']
      ks['keys'].each do |k|
        assert_equal k['privateKeyHex'], to_hex(Qf1.parse_private_key_entry(k['privateKeyEntry']))
        key = held.fetch(k['fingerprint'])
        assert_equal k['publicKeyHex'], to_hex(key.public_key), k['label']
        assert_equal k['fingerprint'], Qf1.fingerprint(key.public_key), k['label']
      end
    end
  end

  # ---- positive[] ------------------------------------------------------------

  def test_positive_cases_decrypt
    env = vectors['positiveEnv']
    assert_equal 9, vectors['positive'].size
    vectors['positive'].each do |p|
      plaintext = Qf1.decrypt(p['ciphertext'], env)
      assert_equal p['plaintext'], plaintext, p['name']
      assert_equal Encoding::UTF_8, plaintext.encoding, p['name']
      assert plaintext.valid_encoding?, p['name']
      assert_equal p['plaintextHex'], to_hex(plaintext.b), p['name']
    end
  end

  # Every intermediate of spec 5 from the vector's fixed ephemeral key.
  def test_positive_cases_reproduce_every_intermediate
    base = "\x09".b + ("\x00".b * 31)
    vectors['positive'].each do |p|
      name = p['name']
      priv_e = hex(p['ephemeralPrivateKeyHex'])
      pub_r = hex(p['recipientPublicKeyHex'])
      e = Qf1.x25519(priv_e, base)
      assert_equal p['ephemeralPublicKeyHex'], to_hex(e), name

      recipient_priv = Qf1.parse_private_key_entry(p['recipientPrivateKeyEntry'])
      assert_equal p['recipientPublicKeyHex'], to_hex(Qf1.public_key_from_private(recipient_priv)), name
      assert_equal p['fingerprint'], Qf1.fingerprint(pub_r), name

      s = Qf1.x25519(priv_e, pub_r)
      assert_equal p['sharedSecretHex'], to_hex(s), name
      assert_equal p['sharedSecretHex'], to_hex(Qf1.x25519(recipient_priv, e)), name

      derived = Qf1.derive(s, e, pub_r)
      assert_equal p['hkdfSaltHex'], to_hex(derived[:salt]), name
      assert_equal p['hkdfInfoHex'], to_hex(Qf1::HKDF_INFO), name
      assert_equal p['prkHex'], to_hex(derived[:prk]), name
      assert_equal p['okmHex'], to_hex(derived[:okm]), name
      assert_equal p['aesKeyHex'], to_hex(derived[:key]), name
      assert_equal p['nonceHex'], to_hex(derived[:nonce]), name

      parsed = Qf1.parse(p['ciphertext'])
      assert_equal p['aadAscii'], parsed.aad, name
      assert_equal p['aadHex'], to_hex(parsed.aad), name
      assert_equal p['keyset'], parsed.keyset, name
      assert_equal p['fingerprint'], parsed.fingerprint, name
      assert_equal p['ephemeralPublicKeyHex'], to_hex(parsed.ephemeral_public_key), name
      assert_equal p['ciphertextAndTagHex'], to_hex(parsed.ciphertext_and_tag), name

      # Seal with the derived key and nonce: byte for byte the vector's blob.
      cipher = OpenSSL::Cipher.new('aes-256-gcm').encrypt
      cipher.key = derived[:key]
      cipher.iv = derived[:nonce]
      cipher.auth_data = parsed.aad
      pt = hex(p['plaintextHex'])
      sealed = (pt.empty? ? ''.b : cipher.update(pt)) + cipher.final + cipher.auth_tag
      assert_equal p['ciphertextAndTagHex'], to_hex(sealed), name
      assert_equal p['blobHex'], to_hex(e + sealed), name
      assert_equal p['ciphertext'], "#{parsed.aad}#{Qf1.encode_base64url(e + sealed)}", name
    end
  end

  # ---- decryptOnly[] ---------------------------------------------------------

  def test_decrypt_only_cases_decrypt
    refute_empty vectors['decryptOnly']
    vectors['decryptOnly'].each do |d|
      plaintext = quietly { Qf1.decrypt(d['ciphertext'], d['env']) }
      assert_equal d['plaintext'], plaintext, d['name']
      assert_equal d['plaintextHex'], to_hex(plaintext.b), d['name']
    end
  end

  # ---- negative[] ------------------------------------------------------------

  def test_every_negative_case_fails_with_its_class
    negatives = vectors['negative']
    assert_equal 66, negatives.size
    negatives.each do |n|
      err = assert_raises(Qf1::Error, n['name']) { quietly { Qf1.decrypt(n['ciphertext'], n['env']) } }
      assert_equal n['expectedError'], err.code, "#{n['name']}: #{err.message}"
      assert err.message.start_with?("qf1 #{n['expectedError']}: "), "#{n['name']}: #{err.message}"
    end
  end

  # mustReject cases are authentic except for the one rule they test: a build
  # that skips the rule decrypts them. Counted separately so the evidence is
  # explicit.
  def test_must_reject_cases_never_decrypt
    must = vectors['negative'].select { |n| n['mustReject'] }
    assert_equal 41, must.size
    must.each do |n|
      assert_raises(Qf1::Error, n['name']) { quietly { Qf1.decrypt(n['ciphertext'], n['env']) } }
    end
  end

  # ---- keyEntryCases[] (private entries and env values) ----------------------

  def test_private_key_entry_cases
    cases = vectors['keyEntryCases'].select { |k| k['kind'] == 'privateKeyEntry' }
    assert_equal 7, cases.size
    cases.each do |k|
      if k['expectedHex']
        assert_equal k['expectedHex'], to_hex(Qf1.parse_private_key_entry(k['input'])), k['name']
      else
        err = assert_raises(Qf1::Error, k['name']) { Qf1.parse_private_key_entry(k['input']) }
        assert_equal k['expectedError'], err.code, k['name']
      end
    end
  end

  def test_env_value_cases
    cases = vectors['keyEntryCases'].select { |k| k['kind'] == 'envValue' }
    assert_equal 20, cases.size
    cases.each do |k|
      if k['expectedFingerprints']
        held = quietly { Qf1.parse_keyset_env(k['keyset'], k['input']) }
        assert_equal k['expectedFingerprints'].sort, held.keys.sort, k['name']
      else
        err = assert_raises(Qf1::Error, k['name']) { Qf1.parse_keyset_env(k['keyset'], k['input']) }
        assert_equal k['expectedError'], err.code, k['name']
      end
    end
  end

  # ---- spec 6.2 step 4: future-version private entries (qfg-0wbpl.6; qf3 and
  # later since qf2 is read, qf2 spec 6.2) ----------------------------------

  def test_future_entries_are_skipped_with_one_warning_naming_position_and_version
    qf1 = vectors['keysets'].find { |ks| ks['name'] == 'QUONFIG_KEYSET_TEST' }['envValue']
    qf3 = "qf3-priv-#{'A' * 86}"
    qf10 = "qf10-priv-#{'B' * 86}"
    warns = []
    held = quietly(warns) { Qf1.parse_keyset_env('QUONFIG_KEYSET_TEST', "#{qf3}, #{qf1},#{qf10}") }
    assert_equal ['b3f48931'], held.keys
    assert_equal 1, warns.size
    assert_includes warns[0], 'QUONFIG_KEYSET_TEST'
    assert_includes warns[0], 'entry 1 (qf3), entry 3 (qf10)'
    refute_includes warns[0], 'A' * 8
    refute_includes warns[0], 'B' * 8
    refute_includes warns[0], qf1
  end

  def test_only_future_entries_hold_no_keys_and_a_qf1_value_is_key_not_held
    n = vectors['negative'].find { |x| x['name'] == 'keyset-only-future-entries' }
    assert_equal 'key_not_held', n['expectedError']
    warns = []
    err = assert_raises(Qf1::Error) { quietly(warns) { Qf1.decrypt(n['ciphertext'], n['env']) } }
    assert_equal 'key_not_held', err.code
    assert_equal [], err.held
    assert_equal 1, warns.size
  end

  def test_a_qf1_only_keyset_does_not_warn
    qf1 = vectors['keysets'].find { |ks| ks['name'] == 'QUONFIG_KEYSET_TEST' }['envValue']
    warns = []
    quietly(warns) { Qf1.parse_keyset_env('QUONFIG_KEYSET_TEST', qf1) }
    assert_empty warns
  end

  # ---- spec rules the vectors pin only indirectly ----------------------------

  def test_unset_keyset_is_keyset_missing_and_names_the_keyset
    err = assert_raises(Qf1::Error) { Qf1.parse_keyset_env('QUONFIG_KEYSET_PROD', nil) }
    assert_equal 'keyset_missing', err.code
    assert_includes err.message, 'QUONFIG_KEYSET_PROD'
  end

  # Spec 9.2: the bad entry is named by its 1-based position among the
  # non-empty pieces left after the trim, never by content.
  def test_keyset_invalid_names_the_position_only
    good = vectors['keysets'].find { |ks| ks['name'] == 'QUONFIG_KEYSET_TEST' }['envValue']
    err = assert_raises(Qf1::Error) { Qf1.parse_keyset_env('QUONFIG_KEYSET_TEST', " , #{good},,\n, not-a-key-xyz ,") }
    assert_equal 'keyset_invalid', err.code
    assert_includes err.message, 'entry 2'
    refute_includes err.message, 'not-a-key-xyz'
    refute_includes err.message, good
  end

  def test_key_not_held_names_needed_and_held_fingerprints
    n = vectors['negative'].find { |x| x['name'] == 'fingerprint-not-held' }
    err = assert_raises(Qf1::Error) { Qf1.decrypt(n['ciphertext'], n['env']) }
    parsed_fp = n['ciphertext'].split(':', -1)[2]
    assert_includes err.message, parsed_fp
    assert_includes err.message, 'b3f48931'
    assert_includes err.message, 'QUONFIG_KEYSET_TEST'
    assert_equal parsed_fp, err.fingerprint
    assert_equal ['b3f48931'], err.held
  end

  # The env var named by an invalid keyset is never read (spec 2).
  def test_invalid_keyset_name_never_reads_the_env
    n = vectors['negative'].find { |x| x['name'] == 'keyset-name-HOME' }
    reads = []
    env = Object.new
    env.define_singleton_method(:[]) do |name|
      reads << name
      n['env'][name]
    end
    err = assert_raises(Qf1::Error) { Qf1.decrypt(n['ciphertext'], env) }
    assert_equal 'invalid_keyset_name', err.code
    assert_empty reads
  end

  # Only the keyset the ciphertext names is read: no other variable.
  def test_decrypt_reads_only_the_named_keyset
    p = vectors['positive'].first
    reads = []
    env = Object.new
    env.define_singleton_method(:[]) do |name|
      reads << name
      TestQf1.vectors['positiveEnv'][name]
    end
    Qf1.decrypt(p['ciphertext'], env)
    assert_equal [p['keyset']], reads.uniq
  end

  # An invalid keyset name is never quoted (a pasted key or plaintext there
  # would reach logs): only its length is reported.
  def test_invalid_keyset_name_is_reported_by_length_only
    pasted = "qf1-priv-#{'Z' * 43}"
    err = assert_raises(Qf1::Error) { Qf1.parse("qf1:#{pasted}:b3f48931:#{'A' * 64}") }
    assert_equal 'invalid_keyset_name', err.code
    refute_includes err.message, pasted
    refute_includes err.message, 'Z' * 8
    assert_includes err.message, "(#{pasted.bytesize} bytes)"
    assert_nil err.keyset
  end

  # A valid keyset name is truncated to 64 characters wherever it is echoed.
  def test_valid_keyset_name_is_truncated_to_64_characters
    name = "QUONFIG_KEYSET_#{'A' * 100}"
    err = assert_raises(Qf1::Error) { Qf1.decrypt("qf1:#{name}:b3f48931:#{'A' * 64}", {}) }
    assert_equal 'keyset_missing', err.code
    refute_includes err.message, name
    assert_includes err.message, "#{name[0, 64]}..."
  end

  # Spec 3.5 step 1: only qf<N> with N a positive integer without a leading
  # zero is unsupported_version.
  def test_qf0_and_qf01_are_malformed
    %w[qf0 qf01 qf00 qf].each do |v|
      err = assert_raises(Qf1::Error) { Qf1.parse("#{v}:QUONFIG_KEYSET:b3f48931:#{'A' * 64}") }
      assert_equal 'malformed', err.code, v
    end
    %w[qf2 qf10 qf99].each do |v|
      err = assert_raises(Qf1::Error) { Qf1.parse("#{v}:QUONFIG_KEYSET:b3f48931:#{'A' * 64}") }
      assert_equal 'unsupported_version', err.code, v
    end
  end

  # Spec 3.5 order: the keyset name (step 3) is checked before the
  # fingerprint (step 4) and the payload (step 5).
  def test_parse_order_keyset_name_before_fingerprint_and_payload
    err = assert_raises(Qf1::Error) { Qf1.parse('qf1:HOME:NOTHEX:***') }
    assert_equal 'invalid_keyset_name', err.code
    err = assert_raises(Qf1::Error) { Qf1.parse('qf1:QUONFIG_KEYSET:NOTHEX:***') }
    assert_equal 'malformed', err.code
    assert_includes err.message, 'fingerprint'
  end

  # Narrow rescues: only GCM's CipherError means decrypt_failed (nil from
  # open_gcm); a wrong-length key is a bug and propagates.
  def test_only_cipher_errors_map_to_decrypt_failed
    key = "\x00".b * 32
    nonce = "\x00".b * 12
    assert_nil Qf1.open_gcm(key, nonce, 'aad'.b, "\x01".b * 20)
    assert_raises(ArgumentError) { Qf1.open_gcm("\x00".b * 5, nonce, 'aad'.b, "\x01".b * 20) }
  end

  # Line-anchor traps: names with an LF are invalid_keyset_name and NO env
  # var is read, even by a lookup that answers every name.
  def test_keyset_names_with_lf_are_rejected_with_no_env_read
    entry = vectors['keysets'].find { |k| k['name'] == 'QUONFIG_KEYSET_TEST' }['envValue']
    %W[QUONFIG_KEYSET_TEST\n HOME\nQUONFIG_KEYSET QUONFIG_KEYSET\nHOME \nQUONFIG_KEYSET].each do |name|
      reads = []
      env = Object.new
      env.define_singleton_method(:[]) do |n|
        reads << n
        entry
      end
      err = assert_raises(Qf1::Error, name.inspect) { Qf1.decrypt("qf1:#{name}:b3f48931:#{'A' * 64}", env) }
      assert_equal 'invalid_keyset_name', err.code, name.inspect
      assert_empty reads, name.inspect
    end
    vectors['negative'].select { |n| n['expectedError'] == 'invalid_keyset_name' }.each do |n|
      reads = []
      env = Object.new
      env.define_singleton_method(:[]) do |x|
        reads << x
        entry
      end
      assert_raises(Qf1::Error) { Qf1.decrypt(n['ciphertext'], env) }
      assert_empty reads, n['name']
    end
  end

  # Only space, tab, CR and LF are trimmed: every other whitespace-like
  # character around an entry makes the keyset keyset_invalid.
  def test_other_whitespace_around_an_env_entry_is_keyset_invalid
    entry = vectors['keysets'].find { |k| k['name'] == 'QUONFIG_KEYSET_TEST' }['envValue']
    chars = { 'VT' => "\v", 'FF' => "\f", 'NBSP' => "\u00a0", 'U+2028' => "\u2028", 'U+2029' => "\u2029",
              'BOM' => "\ufeff", 'NEL' => "\u0085", 'U+3000' => "\u3000", 'ZWSP' => "\u200b", 'NUL' => "\u0000" }
    chars.each do |label, ch|
      ["#{ch}#{entry}", "#{entry}#{ch}", " #{ch} #{entry}"].each do |value|
        err = assert_raises(Qf1::Error, label) { Qf1.parse_keyset_env('QUONFIG_KEYSET_TEST', value) }
        assert_equal 'keyset_invalid', err.code, label
      end
    end
    assert_equal ['b3f48931'], Qf1.parse_keyset_env('QUONFIG_KEYSET_TEST', " \t\r\n#{entry}\r\n\t ,").keys
  end

  # HeldKey exposes no key bytes: no private_key reader, not a Struct (no
  # to_a/to_h/deconstruct), and inspect/to_s show the fingerprint only.
  def test_held_key_exposes_no_key_bytes
    ks = vectors['keysets'].find { |k| k['name'] == 'QUONFIG_KEYSET_TEST' }
    key = Qf1.parse_keyset_env(ks['name'], ks['envValue']).values.first
    %i[private_key to_a to_h deconstruct deconstruct_keys members each].each do |m|
      refute_respond_to key, m, m
    end
    refute_kind_of Struct, key
    assert_equal "#<Quonfig::Qf1::HeldKey fingerprint=#{ks['keys'][0]['fingerprint']}>", key.inspect
    assert_equal key.inspect, key.to_s
    assert_equal ks['keys'][0]['publicKeyHex'], key.public_key.unpack1('H*')
    assert_kind_of OpenSSL::PKey::PKey, key.pkey
  end

  # Collect every String reachable from the cache (hash keys and values,
  # object ivars, arrays).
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

  # The keyset cache is keyed by name, holds no entry text or key bytes, and
  # is replaced when the env value changes and dropped when it is unset or
  # empty, so a rotated-out private key does not stay in memory.
  def test_keyset_cache_holds_no_secrets_and_drops_old_values
    Qf1.clear_keyset_cache!
    p = vectors['positive'].find { |c| c['name'] == 'short-ascii' }
    env = vectors['positiveEnv'].dup
    old_entry = env['QUONFIG_KEYSET_TEST']
    other_entry = env['QUONFIG_KEYSET']
    secret_forms = lambda do |entry|
      bytes = Qf1.parse_private_key_entry(entry)
      [entry, entry.sub('qf1-priv-', ''), bytes, bytes.unpack1('H*')]
    end
    assert_equal p['plaintext'], Qf1.decrypt(p['ciphertext'], env)
    strings = cache_strings(Qf1.instance_variable_get(:@keyset_cache))
    secret_forms.call(old_entry).each { |f| strings.each { |s| refute_includes s.b, f.b } }

    env['QUONFIG_KEYSET_TEST'] = other_entry # rotate: the old key is no longer held
    assert_raises(Qf1::Error) { Qf1.decrypt(p['ciphertext'], env) }
    assert_equal 1, Qf1.keyset_cache_size
    held = Qf1.instance_variable_get(:@keyset_cache).values.first
    fps = cache_strings(held).grep(/\A[0-9a-f]{8}\z/)
    refute_includes fps, p['fingerprint'], 'the rotated-out key is still cached'
    strings = cache_strings(Qf1.instance_variable_get(:@keyset_cache))
    (secret_forms.call(old_entry) + secret_forms.call(other_entry)).each { |f| strings.each { |s| refute_includes s.b, f.b } }

    env['QUONFIG_KEYSET_TEST'] = ''
    assert_raises(Qf1::Error) { Qf1.decrypt(p['ciphertext'], env) }
    assert_equal 0, Qf1.keyset_cache_size, 'an empty variable keeps no entry'
    env['QUONFIG_KEYSET_TEST'] = old_entry
    assert_equal p['plaintext'], Qf1.decrypt(p['ciphertext'], env)
    env.delete('QUONFIG_KEYSET_TEST')
    assert_raises(Qf1::Error) { Qf1.decrypt(p['ciphertext'], env) }
    assert_equal 0, Qf1.keyset_cache_size, 'an unset variable keeps no entry'
  end

  # Narrow rescue in x25519: a PKeyError that is not the small-order refusal
  # escapes.
  def test_other_pkey_error_from_derive_escapes_x25519
    pkey = Qf1.private_pkey("\x01".b * 32)
    pkey.define_singleton_method(:derive) { |_| raise OpenSSL::PKey::PKeyError, 'other' }
    err = assert_raises(OpenSSL::PKey::PKeyError) { Qf1.x25519(pkey, "\x09".b + ("\x00".b * 31)) }
    assert_equal 'other', err.message
  end

  # Only an OpenSSL refusal that means the algorithm is unsupported or
  # disallowed is unsupported_platform; any other PKeyError is decrypt_failed
  # without the library's text.
  def test_openssl_refusals_are_classified_narrowly
    ['EVP_PKEY_derive_init: operation not supported for this keytype', 'DECODER routines::unsupported',
     'unsupported algorithm', 'algorithm disabled for FIPS'].each do |msg|
      err = assert_raises(Qf1::Error, msg) { Qf1.refused_by_openssl { raise OpenSSL::PKey::PKeyError, msg } }
      assert_equal 'unsupported_platform', err.code, msg
    end
    err = assert_raises(Qf1::Error) { Qf1.refused_by_openssl { raise OpenSSL::PKey::PKeyError, 'odd LIBTEXT-123' } }
    assert_equal 'decrypt_failed', err.code
    assert_includes err.message, 'unexpected error from the crypto library'
    refute_includes err.message, 'LIBTEXT'
    assert_nil err.cause
    assert_raises(ArgumentError) { Qf1.refused_by_openssl { raise ArgumentError, 'not mapped' } }
  end

  # Parsing comes before the platform check: on a runtime without X25519 a
  # malformed value is still malformed (spec 3.5 decides the class).
  def test_parse_runs_before_the_platform_check
    Qf1.stub(:x25519_supported?, false) do
      err = assert_raises(Qf1::Error) { Qf1.decrypt('qf1:QUONFIG_KEYSET:BAD:x', {}) }
      assert_equal 'malformed', err.code
      err = assert_raises(Qf1::Error) { Qf1.decrypt("qf1:QUONFIG_KEYSET:b3f48931:#{'A' * 64}", {}) }
      assert_equal 'unsupported_platform', err.code
    end
  end

  def test_non_string_value_is_malformed
    [nil, 42, :sym, ['qf1:a']].each do |v|
      err = assert_raises(Qf1::Error) { Qf1.parse(v) }
      assert_equal 'malformed', err.code
    end
  end

  def test_invalid_utf8_input_strings_are_malformed_not_argument_errors
    err = assert_raises(Qf1::Error) { Qf1.parse("qf1:QUONFIG_KEYSET:b3f48931:\xff".dup.force_encoding('UTF-8')) }
    assert_equal 'malformed', err.code
    err = assert_raises(Qf1::Error) { Qf1.parse_keyset_env('QUONFIG_KEYSET', "\xff".dup.force_encoding('UTF-8')) }
    assert_equal 'keyset_invalid', err.code
  end

  # A cached keyset follows the env var's current value (ITD cases share a
  # process and some read a secret with no keyset set).
  def test_keyset_cache_follows_the_current_env_value
    p = vectors['positive'].first
    env = vectors['positiveEnv'].dup
    assert_equal p['plaintext'], Qf1.decrypt(p['ciphertext'], env)
    env.delete(p['keyset'])
    err = assert_raises(Qf1::Error) { Qf1.decrypt(p['ciphertext'], env) }
    assert_equal 'keyset_missing', err.code
    env[p['keyset']] = vectors['positiveEnv']['QUONFIG_KEYSET']
    err = assert_raises(Qf1::Error) { Qf1.decrypt(p['ciphertext'], env) }
    assert_equal 'key_not_held', err.code
    env[p['keyset']] = vectors['positiveEnv'][p['keyset']]
    assert_equal p['plaintext'], Qf1.decrypt(p['ciphertext'], env)
  end

  # A small-order refusal from OpenSSL is the all-zero failure (spec 5.2); any
  # other library error propagates.
  def test_only_the_derivation_refusal_maps_to_all_zero
    assert_equal "\x00".b * 32, Qf1.x25519("\x01".b * 32, "\x00".b * 32)
    assert Qf1.derivation_refusal?(OpenSSL::PKey::PKeyError.new('EVP_PKEY_derive: failed during derivation'))
    refute Qf1.derivation_refusal?(OpenSSL::PKey::PKeyError.new('something else entirely'))
    refute Qf1.derivation_refusal?(ArgumentError.new('failed during derivation'))
  end

  def test_wrong_length_x25519_input_is_a_bug_not_all_zero
    assert_raises(ArgumentError) { Qf1.x25519("\x01".b * 31, "\x09".b * 32) }
  end
end
