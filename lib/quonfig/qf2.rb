# frozen_string_literal: true

require 'openssl'
require 'digest'

module Quonfig
  # qf2 secrets reader (qfg-71so0.6). Normative spec:
  # project/plans/secrets-qf2-spec.md, a delta on the qf1 spec.
  #
  #   qf2:<KEYSET>:<FINGERPRINT>:<base64url-no-pad(CT || C || T)>
  #   X-Wing KEM (ML-KEM-768 + X25519, draft-connolly-cfrg-xwing-kem-11) in
  #   place of qf1's X25519, then the same HKDF-SHA256 and AES-256-GCM.
  #
  # Everything that is not X-Wing is Qf1's: the header parse, base64url, the
  # keyset env var and its cache, the lookup, HKDF, GCM and the UTF-8 rule.
  # Read side only: this SDK never encrypts.
  #
  # X-Wing needs the openssl gem >= 4.1 (PKey#decapsulate, Digest#squeeze)
  # on OpenSSL >= 3.5 (ML-KEM-768). The SDK adds no dependency and raises no
  # floor for it (qf2 spec 9.4): it probes once per process, and on a runtime
  # that cannot, each qf2 value fails with unsupported_runtime while qf1
  # values keep working.
  #
  # @api private
  module Qf2
    # A qf2 reader failure: Qf1::Error (same classes, same fields) with the
    # `qf2 ` message prefix (spec 9.2).
    class Error < Quonfig::Qf1::Error
      def initialize(code, detail, **opts)
        super(code, detail, **opts, version: 'qf2')
      end
    end

    # One held qf2 key: the 1216-byte X-Wing public key and the two parsed
    # OpenSSL keys (ML-KEM-768 and X25519), expanded once at keyset parse
    # (spec 8). Not a Struct and with no reader for the seed or the expanded
    # bytes, so nothing hands key bytes out.
    class HeldKey
      attr_reader :public_key, :mlkem, :x25519, :x25519_public_key, :fingerprint

      def initialize(public_key, mlkem, x25519)
        @public_key = public_key.dup.freeze
        @x25519_public_key = @public_key.byteslice(MLKEM_PUBLIC_KEY_LENGTH, 32).freeze
        @mlkem = mlkem
        @x25519 = x25519
        @fingerprint = Quonfig::Qf1.fingerprint(@public_key).freeze
        freeze
      end

      def format
        'qf2'
      end

      def inspect
        "#<Quonfig::Qf2::HeldKey fingerprint=#{@fingerprint}>"
      end
      alias to_s inspect
    end

    Parsed = Struct.new(:keyset, :fingerprint, :kem_ciphertext, :ciphertext_and_tag, :aad)

    HKDF_INFO = 'quonfig.com/qf2/X-Wing'.b.freeze
    XWING_LABEL = ['5c2e2f2f5e5c'].pack('H*').freeze
    PRIVATE_KEY_PREFIX = 'qf2-priv-'
    MLKEM_PUBLIC_KEY_LENGTH = 1184
    MLKEM_CIPHERTEXT_LENGTH = 1088
    PUBLIC_KEY_LENGTH = 1216
    KEM_CIPHERTEXT_LENGTH = 1120
    MIN_PAYLOAD = 1136
    # A seed-only PKCS#8 ML-KEM-768 private key (RFC 9935 / FIPS 203 seed
    # d || z, 64 bytes): the prefix, then the seed. OpenSSL 3.5 imports it.
    PKCS8_MLKEM768_SEED_PREFIX = ['3054020100300b060960864801650304040204428040'].pack('H*').freeze
    ZERO32 = ("\x00".b * 32).freeze
    REQUIREMENT = 'the openssl gem 4.1 or later on OpenSSL 3.5 or later'

    @supported = nil

    module_function

    # Decrypt the stored qf2 value +value+ (spec 8). Same contract as
    # Qf1.decrypt; raises Qf2::Error.
    def decrypt(value, env = ENV)
      parsed = parse(value)
      ensure_xwing!(parsed)
      held = as_qf2 do
        Quonfig::Qf1.refused_by_openssl { Quonfig::Qf1.keyset(parsed.keyset, env[parsed.keyset], needed: parsed.fingerprint) }
      end
      key = held[parsed.fingerprint]
      # Lookup by keyset, format and fingerprint: a qf1 key is never tried.
      raise Quonfig::Qf1.key_not_held(parsed, held, Error) if key.nil? || key.format != 'qf2'

      shared = as_qf2 { Quonfig::Qf1.refused_by_openssl { decapsulate(key, parsed.kem_ciphertext) } }
      if shared[:x25519_shared_secret] == ZERO32
        raise Error.new('invalid_ephemeral_key',
                        "the X25519 part of the ciphertext of a value on #{shown(parsed)} gives an all-zero shared secret",
                        keyset: parsed.keyset, fingerprint: parsed.fingerprint)
      end

      derived = Quonfig::Qf1.derive(shared[:shared_secret], parsed.kem_ciphertext, key.public_key, info: HKDF_INFO)
      Quonfig::Qf1.open_plaintext(derived, parsed, Error)
    end

    # Spec 3.5: qf1's steps 1 to 5 with `qf2:` and a 1136-byte minimum, then
    # the top-bit rule on ct_X (payload byte 1119). ct_M is not inspected.
    def parse(value)
      keyset_name, fp, payload, aad = Quonfig::Qf1.parse_header(value, 'qf2', MIN_PAYLOAD, Error)
      kem_ciphertext = payload.byteslice(0, KEM_CIPHERTEXT_LENGTH)
      raise Error.new('malformed', 'the X25519 part of the ciphertext has its top bit set') if kem_ciphertext.getbyte(KEM_CIPHERTEXT_LENGTH - 1).anybits?(0x80)

      Parsed.new(keyset_name, fp, kem_ciphertext,
                 payload.byteslice(KEM_CIPHERTEXT_LENGTH, payload.bytesize - KEM_CIPHERTEXT_LENGTH), aad)
    end

    # Spec 6.1: `qf2-priv-` + exactly 43 canonical base64url characters (the
    # 32-byte X-Wing seed). Returns the seed. Needs no X-Wing, so a runtime
    # without it still checks the form (spec 6.2).
    def parse_private_key_entry(entry)
      Quonfig::Qf1.parse_private_key_entry(entry, PRIVATE_KEY_PREFIX)
    end

    # Spec 5.2 key expansion: SHAKE256(seed, 96 bytes).
    def expand_seed(seed)
      raise ArgumentError, 'an X-Wing seed is 32 bytes' unless seed.bytesize == 32

      digest = OpenSSL::Digest.new('SHAKE256')
      digest << seed.b
      digest.squeeze(96)
    end

    # The held key for a 32-byte seed (spec 5.2): ML-KEM-768 from
    # expanded[0:64] (d || z), X25519 from expanded[64:96].
    def held_key(seed)
      expanded_key(expand_seed(seed))
    end

    def expanded_key(expanded)
      raise ArgumentError, 'an expanded X-Wing key is 96 bytes' unless expanded.bytesize == 96

      mlkem = OpenSSL::PKey.read(PKCS8_MLKEM768_SEED_PREFIX + expanded.byteslice(0, 64))
      x25519 = Quonfig::Qf1.private_pkey(expanded.byteslice(64, 32))
      public_key = mlkem.raw_public_key.b + Quonfig::Qf1.x25519(x25519, Quonfig::Qf1::BASE_POINT)
      raise ArgumentError, 'unexpected ML-KEM public key length' unless public_key.bytesize == PUBLIC_KEY_LENGTH

      HeldKey.new(public_key, mlkem, x25519)
    end

    # Spec 5.2 decapsulate. ML-KEM never fails on 1088 bytes (implicit
    # rejection: a wrong ciphertext gives a pseudorandom secret and the GCM
    # tag fails). An X25519 small-order refusal is 32 zero bytes, which the
    # caller turns into invalid_ephemeral_key.
    def decapsulate(key, kem_ciphertext)
      raise ArgumentError, 'an X-Wing ciphertext is 1120 bytes' unless kem_ciphertext.bytesize == KEM_CIPHERTEXT_LENGTH

      ct_x = kem_ciphertext.byteslice(MLKEM_CIPHERTEXT_LENGTH, 32)
      ss_m = key.mlkem.decapsulate(kem_ciphertext.byteslice(0, MLKEM_CIPHERTEXT_LENGTH)).b
      ss_x = Quonfig::Qf1.x25519(key.x25519, ct_x)
      ss = OpenSSL::Digest.digest('SHA3-256', ss_m + ss_x + ct_x + key.x25519_public_key + XWING_LABEL)
      { mlkem_shared_secret: ss_m, x25519_shared_secret: ss_x, shared_secret: ss }
    end

    # Spec 9.4: decided once per process by probing for the primitives
    # (ML-KEM-768 key import from a seed, decapsulation, SHA3-256, SHAKE256,
    # X25519), never by comparing version numbers. Lazy, so a runtime
    # without them never fails at require.
    def xwing_supported?
      return @supported unless @supported.nil?

      @supported =
        begin
          OpenSSL::PKey::PKey.method_defined?(:decapsulate) &&
            OpenSSL::Digest.method_defined?(:squeeze) &&
            Quonfig::Qf1.x25519_supported? &&
            probe
        rescue StandardError
          false
        end
    end

    def probe
      key = held_key("\x01".b * 32)
      shared = decapsulate(key, ("\x00".b * MLKEM_CIPHERTEXT_LENGTH) + Quonfig::Qf1::BASE_POINT)
      key.public_key.bytesize == PUBLIC_KEY_LENGTH && shared[:mlkem_shared_secret].bytesize == 32 &&
        shared[:shared_secret].bytesize == 32
    end

    def runtime_description
      library = defined?(OpenSSL::OPENSSL_LIBRARY_VERSION) ? OpenSSL::OPENSSL_LIBRARY_VERSION : 'unknown OpenSSL'
      "Ruby #{RUBY_VERSION}, openssl gem #{OpenSSL::VERSION}, #{library}"
    end

    # Spec 8 step 2, after parsing and before any env var is read.
    def ensure_xwing!(parsed)
      return if xwing_supported?

      raise Error.new('unsupported_runtime',
                      "value is encrypted to #{shown(parsed)} with a post-quantum key; " \
                      "this needs #{REQUIREMENT} (running #{runtime_description}). " \
                      "Add gem 'openssl', '>= 4.1' to the Gemfile on a Ruby built against OpenSSL 3.5 or later",
                      keyset: parsed.keyset, fingerprint: parsed.fingerprint)
    end

    def shown(parsed)
      "#{Quonfig::Qf1.shown_keyset(parsed.keyset)} fingerprint #{parsed.fingerprint}"
    end

    # A Qf1::Error raised by the shared machinery while reading a qf2 value
    # is reported as qf2 (spec 9.2), same class and fields.
    def as_qf2
      yield
    rescue Error
      raise
    rescue Quonfig::Qf1::Error => e
      code = e.code == 'unsupported_platform' ? 'unsupported_runtime' : e.code
      raise Error.new(code, e.detail, keyset: e.keyset, fingerprint: e.fingerprint, held: e.held, entry: e.entry), cause: nil
    end
  end
end
