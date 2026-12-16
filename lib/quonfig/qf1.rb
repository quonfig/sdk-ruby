# frozen_string_literal: true

require 'openssl'
require 'digest'

module Quonfig
  # qf1 secrets reader (qfg-8seuf.11). Normative spec:
  # project/plans/secrets-qf1-spec.md (approved 2026-11-24).
  #
  #   qf1:<KEYSET>:<FINGERPRINT>:<base64url-no-pad(E || C || T)>
  #   X25519 (RFC 7748) + HKDF-SHA256 (RFC 5869, written out from HMAC) +
  #   AES-256-GCM, with the header `qf1:<KEYSET>:<FINGERPRINT>:` as the AAD.
  #
  # The private key is looked up by (keyset name, fingerprint) in the env var
  # named by the keyset; keys are never tried one after another. Read side
  # only: this SDK never encrypts.
  #
  # Error text follows spec 9.2: it names keysets, fingerprints and entry
  # positions, never key material, env values, the payload or plaintext.
  #
  # Every input is handled as bytes (ASCII-8BIT), so an invalid-UTF-8 string
  # is a parse failure, never an ArgumentError from a regex.
  #
  # @api private
  module Qf1
    LOG = Quonfig::InternalLogger.new(self)

    # A reader failure. +code+ is the spec 9.1 class name. +version+ is the
    # format of the value being read (`qf1`, or `qf2` for Qf2::Error) and
    # starts the message (spec 9.2). +detail+ is the message without it.
    class Error < StandardError
      attr_reader :code, :keyset, :fingerprint, :held, :entry, :detail, :version

      def initialize(code, detail, keyset: nil, fingerprint: nil, held: nil, entry: nil, version: 'qf1')
        @code = code
        @detail = detail
        @keyset = keyset
        @fingerprint = fingerprint
        @held = held
        @entry = entry
        @version = version
        super("#{version} #{code}: #{detail}")
      end
    end

    # One held qf1 key: the public key and the parsed OpenSSL key (kept so a
    # read does not re-parse DER). Deliberately not a Struct and with no
    # reader for the private bytes, so nothing hands key bytes out. A keyset
    # may also hold Qf2::HeldKey values; #format tells them apart.
    class HeldKey
      attr_reader :public_key, :pkey, :fingerprint

      def format
        'qf1'
      end

      def initialize(public_key, pkey)
        @public_key = public_key.dup.freeze
        @pkey = pkey
        @fingerprint = Quonfig::Qf1.fingerprint(@public_key).freeze
        freeze
      end

      def inspect
        "#<Quonfig::Qf1::HeldKey fingerprint=#{@fingerprint}>"
      end
      alias to_s inspect
    end

    # A cached keyset: the SHA-256 of the env value it was parsed from (not
    # the value) and the held keys.
    CachedKeyset = Struct.new(:digest, :held)
    Parsed = Struct.new(:keyset, :fingerprint, :ephemeral_public_key, :ciphertext_and_tag, :aad)

    HKDF_INFO = 'quonfig.com/qf1/X25519'.b.freeze
    OKM_LENGTH = 44
    TAG_LENGTH = 16
    MIN_PAYLOAD = 48
    PRIVATE_KEY_PREFIX = 'qf1-priv-'
    # qf2 spec 6.2 step 4: a private entry of a FUTURE qf version (qf3 ..
    # qf9, qf10, ...). It is skipped with a warning, not parsed and not
    # counted, so a keyset can hold a later key beside its qf1 and qf2 keys.
    # qf2 is no longer future: a `qf2-priv-` entry is parsed (Qf2). Anything
    # else that is not a qf1 or qf2 private key (qf0, qf01, upper case, a
    # public entry, a bad character, an empty body) is keyset_invalid.
    # Group 1 is the version prefix (`qf3`).
    FUTURE_PRIVATE_ENTRY_RE = /\A(qf(?:[3-9]|[1-9][0-9]+))-priv-[A-Za-z0-9_-]+\z/n
    ENTRY_BODY_LENGTH = 43

    # Full-string matches (\A...\z): Ruby's ^ and $ are line anchors.
    KEYSET_NAME_RE = /\AQUONFIG_KEYSET(?:_[A-Z0-9]+)*\z/n
    KEYSET_NAME_PATTERN = '^QUONFIG_KEYSET(_[A-Z0-9]+)*$'
    FINGERPRINT_RE = /\A[0-9a-f]{8}\z/n
    BASE64URL_RE = /\A[A-Za-z0-9_-]+\z/n
    OTHER_VERSION_RE = /\Aqf[1-9][0-9]*:/n
    # Spec 6.2: strip ONLY space, tab, CR and LF (never String#strip, which
    # also removes NUL, VT and FF).
    ENV_TRIM_LEADING_RE = /\A[ \t\r\n]+/n
    ENV_TRIM_TRAILING_RE = /[ \t\r\n]+\z/n

    PKCS8_X25519_PREFIX = ['302e020100300506032b656e04220420'].pack('H*').freeze
    SPKI_X25519_PREFIX = ['302a300506032b656e032100'].pack('H*').freeze
    BASE_POINT = ("\x09".b + ("\x00".b * 31)).freeze
    ZERO32 = ("\x00".b * 32).freeze
    KEYSET_CACHE_MAX = 64

    @keyset_cache = {}
    @keyset_cache_mutex = Mutex.new
    @supported = nil

    module_function

    # Decrypt the stored value +value+ (spec 8). +env+ answers #[] with the
    # value of an env var or nil (ENV, a Hash). Only the env var named by the
    # ciphertext's keyset is read, and only after that name passes spec 2.
    # Returns a valid UTF-8 String; raises Qf1::Error.
    def decrypt(value, env = ENV)
      parsed = parse(value)
      ensure_supported!
      held = refused_by_openssl { keyset(parsed.keyset, env[parsed.keyset], needed: parsed.fingerprint) }
      key = held[parsed.fingerprint]
      # Lookup is by keyset, format and fingerprint (qf2 spec 8 step 4): a
      # qf2 key with this fingerprint is never tried.
      raise key_not_held(parsed, held, Error) if key.nil? || key.format != 'qf1'

      shared = refused_by_openssl { x25519(key.pkey, parsed.ephemeral_public_key) }
      if shared == ZERO32
        raise Error.new('invalid_ephemeral_key',
                        "the ephemeral key of a value on #{shown_keyset(parsed.keyset)} fingerprint #{parsed.fingerprint} " \
                        'gives an all-zero shared secret', keyset: parsed.keyset, fingerprint: parsed.fingerprint)
      end

      derived = derive(shared, parsed.ephemeral_public_key, key.public_key)
      open_plaintext(derived, parsed, Error)
    end

    # Spec 8 steps 6 and 7, shared by qf1 and qf2: AES-256-GCM open with the
    # derived key and nonce, then strict UTF-8 (spec 3.3: reject, never
    # replace; a leading BOM stays). +parsed+ answers keyset, fingerprint,
    # aad and ciphertext_and_tag; +error_class+ is Error or Qf2::Error.
    def open_plaintext(derived, parsed, error_class)
      plaintext = open_gcm(derived[:key], derived[:nonce], parsed.aad, parsed.ciphertext_and_tag)
      if plaintext.nil?
        raise error_class.new('decrypt_failed',
                              "authentication failed for a value on #{shown_keyset(parsed.keyset)} fingerprint #{parsed.fingerprint}",
                              keyset: parsed.keyset, fingerprint: parsed.fingerprint)
      end

      plaintext.force_encoding(Encoding::UTF_8)
      unless plaintext.valid_encoding?
        raise error_class.new('decrypt_failed',
                              "the value on #{shown_keyset(parsed.keyset)} fingerprint #{parsed.fingerprint} is not valid UTF-8",
                              keyset: parsed.keyset, fingerprint: parsed.fingerprint)
      end

      plaintext
    end

    # key_not_held (spec 9.2). Lists every fingerprint held in either format;
    # when the keyset holds a key of another format each is marked with its
    # format (qf2 spec 9.2), so a qf1-only keyset reads as it always has.
    def key_not_held(parsed, held, error_class)
      fps = held.keys.sort
      mark = error_class != Error || held.each_value.any? { |k| k.format != 'qf1' }
      shown = mark ? fps.map { |fp| "#{fp} (#{held[fp].format})" } : fps
      error_class.new('key_not_held',
                      "value is encrypted to #{shown_keyset(parsed.keyset)} fingerprint #{parsed.fingerprint}; " \
                      "this runtime holds #{shown_keyset(parsed.keyset)} fingerprints [#{shown.join(', ')}]",
                      keyset: parsed.keyset, fingerprint: parsed.fingerprint, held: fps)
    end

    # Spec 3.5, in order: the first failing step decides the class. Does not
    # reject a small-order E (decrypt checks the shared secret instead).
    def parse(value)
      keyset_name, fp, payload, aad = parse_header(value, 'qf1', MIN_PAYLOAD, Error)
      ephemeral = payload.byteslice(0, 32)
      raise Error.new('malformed', 'ephemeral key has its top bit set') if ephemeral.getbyte(31).anybits?(0x80)

      Parsed.new(keyset_name, fp, ephemeral, payload.byteslice(32, payload.bytesize - 32), aad)
    end

    # Spec 3.5 steps 1 to 5, shared by qf1 and qf2 (qf2 spec 3.5): the
    # version prefix, four fields, the keyset name, the fingerprint and the
    # strict base64url payload of at least +min_payload+ bytes. Returns
    # [keyset, fingerprint, payload bytes, AAD]; the AAD is the header
    # `<version>:<KEYSET>:<FINGERPRINT>:` (spec 5.4).
    def parse_header(value, version, min_payload, error_class)
      raise error_class.new('malformed', 'value is not a string') unless value.is_a?(String)

      text = value.b
      unless text.start_with?("#{version}:")
        raise error_class.new('unsupported_version', 'value uses a secret format version this SDK does not read') if text.match?(OTHER_VERSION_RE)

        raise error_class.new('malformed', "value does not start with \"#{version}:\"")
      end

      fields = text.split(':', -1)
      raise error_class.new('malformed', "value has #{fields.size} colon-separated fields, expected 4") unless fields.size == 4

      _version, keyset_name, fp, payload_text = fields
      unless keyset_name.match?(KEYSET_NAME_RE)
        # Never quote it: a writer-controlled field may hold a pasted key or
        # plaintext, and this text reaches logs.
        raise error_class.new('invalid_keyset_name',
                              "keyset name (#{keyset_name.bytesize} bytes) does not match #{KEYSET_NAME_PATTERN}")
      end
      raise error_class.new('malformed', 'fingerprint is not 8 lowercase hex characters') unless fp.match?(FINGERPRINT_RE)

      payload = decode_base64url(payload_text)
      raise error_class.new('malformed', 'payload is not canonical unpadded base64url') if payload.nil?
      raise error_class.new('malformed', "payload is #{payload.bytesize} bytes, below the #{min_payload}-byte minimum") if payload.bytesize < min_payload

      keyset_name = keyset_name.dup.force_encoding(Encoding::US_ASCII).freeze
      fp = fp.dup.force_encoding(Encoding::US_ASCII).freeze
      [keyset_name, fp, payload, "#{version}:#{keyset_name}:#{fp}:".b.freeze]
    end

    # Spec 6.2 behind a cache keyed by keyset NAME. Each entry stores a
    # SHA-256 of the env value it came from, never the value: a changed value
    # replaces the entry, and an unset, empty or unparseable one drops it, so
    # a rotated-out private key does not stay in memory. At most
    # KEYSET_CACHE_MAX names (writer-chosen) are kept.
    def keyset(name, value, needed: nil)
      if value.nil? || value.empty?
        drop_cached_keyset(name)
        raise Error.new('keyset_missing', missing_detail(name, needed), keyset: name) if value.nil?
      end

      digest = Digest::SHA256.digest(value.b)
      cached = @keyset_cache_mutex.synchronize { @keyset_cache[name] }
      return cached.held if cached && cached.digest == digest

      begin
        held = parse_keyset_env(name, value, needed: needed)
      rescue Error
        drop_cached_keyset(name)
        raise
      end
      @keyset_cache_mutex.synchronize do
        @keyset_cache.clear if @keyset_cache.size >= KEYSET_CACHE_MAX && !@keyset_cache.key?(name)
        @keyset_cache[name.dup.freeze] = CachedKeyset.new(digest, held).freeze
      end
      held
    end

    def drop_cached_keyset(name)
      @keyset_cache_mutex.synchronize { @keyset_cache.delete(name) }
    end

    def clear_keyset_cache!
      @keyset_cache_mutex.synchronize { @keyset_cache.clear }
    end

    def keyset_cache_size
      @keyset_cache_mutex.synchronize { @keyset_cache.size }
    end

    # Parse a keyset env var value (nil = unset) into fingerprint => held key
    # (qf2 spec 6.2: one env var holds qf1 and qf2 entries in any order; a
    # Qf1::HeldKey or Qf2::HeldKey, told apart by #format). On a runtime
    # without X-Wing a well-formed qf2 entry is "held, not usable": checked
    # for form, left out of the map and the collision check, not warned
    # about (the first qf2 value says what is missing).
    def parse_keyset_env(name, value, needed: nil)
      raise Error.new('keyset_missing', missing_detail(name, needed), keyset: name) if value.nil?

      pieces = value.to_s.b.split(',', -1)
                    .map { |piece| piece.sub(ENV_TRIM_LEADING_RE, '').sub(ENV_TRIM_TRAILING_RE, '') }
                    .reject(&:empty?)
      raise Error.new('keyset_missing', "#{shown_keyset(name)} is set but holds no keys", keyset: name) if pieces.empty?

      held = {}
      skipped = []
      pieces.each_with_index do |piece, index|
        future = FUTURE_PRIVATE_ENTRY_RE.match(piece)
        if future
          skipped << "entry #{index + 1} (#{future[1]})"
          next
        end

        qf2 = piece.start_with?(Quonfig::Qf2::PRIVATE_KEY_PREFIX)
        private_key =
          begin
            qf2 ? Quonfig::Qf2.parse_private_key_entry(piece) : parse_private_key_entry(piece)
          rescue Error => e
            raise unless e.code == 'invalid_key_entry'

            raise Error.new('keyset_invalid', "#{shown_keyset(name)} entry #{index + 1} is not a qf1 or qf2 private key",
                            keyset: name, entry: index + 1), cause: nil
          end
        # Held, not usable: the form is checked, the key cannot be derived.
        next if qf2 && !Quonfig::Qf2.xwing_supported?

        key = qf2 ? Quonfig::Qf2.held_key(private_key) : HeldKey.new(public_key_from_private(private_key), private_pkey(private_key))
        existing = held[key.fingerprint]
        if existing
          # One key, written twice or (qf1) clamp-equivalent. A qf1 and a qf2
          # key never compare equal (their public keys differ in length), so
          # a shared fingerprint across formats is a collision (qf2 spec 4).
          next if existing.public_key == key.public_key

          raise Error.new('keyset_invalid', "#{shown_keyset(name)} holds two different keys with fingerprint #{key.fingerprint}",
                          keyset: name, fingerprint: key.fingerprint)
        end
        held[key.fingerprint] = key
      end
      warn_skipped_entries(name, skipped) unless skipped.empty?
      held.freeze
    end

    # One warning per parse that skipped future-version entries. Names the
    # keyset, the 1-based positions and the version prefixes only, never an
    # entry's body. A keyset is parsed again only when its env value changes,
    # so this is not repeated on every read.
    def warn_skipped_entries(name, skipped)
      one = skipped.size == 1
      LOG.warn "quonfig: #{shown_keyset(name)} #{skipped.join(', ')} " \
               "#{one ? 'is a private key' : 'are private keys'} of a newer secret format than this " \
               "version of the SDK reads; #{one ? 'it is' : 'they are'} ignored"
    end

    # Spec 6.1: `qf1-priv-` + exactly 43 canonical base64url characters (32
    # bytes, stored unclamped). Returns the 32 raw bytes. +prefix+ is
    # `qf2-priv-` for a qf2 entry (qf2 spec 6.1: the same form).
    def parse_private_key_entry(entry, prefix = PRIVATE_KEY_PREFIX)
      text = entry.is_a?(String) ? entry.b : nil
      raise Error.new('invalid_key_entry', "private key entry does not start with \"#{prefix}\"") unless text&.start_with?(prefix)

      body = text.byteslice(prefix.bytesize, text.bytesize)
      bytes = body.bytesize == ENTRY_BODY_LENGTH ? decode_base64url(body) : nil
      unless bytes && bytes.bytesize == 32
        raise Error.new('invalid_key_entry',
                        "private key entry is not \"#{prefix}\" followed by #{ENTRY_BODY_LENGTH} " \
                        'canonical base64url characters')
      end

      bytes
    end

    # Spec 3.4: unpadded RFC 4648 section 5, strictly. nil on any failure.
    def decode_base64url(text)
      return nil if text.empty? || !text.match?(BASE64URL_RE) || text.bytesize % 4 == 1

      padded = text.tr('-_', '+/')
      padded += '=' * ((4 - (padded.bytesize % 4)) % 4)
      bytes = padded.unpack1('m0')
      encode_base64url(bytes) == text ? bytes : nil
    rescue ArgumentError
      nil
    end

    def encode_base64url(bytes)
      [bytes].pack('m0').tr('+/', '-_').delete('=')
    end

    # Spec 4: lowercase hex of SHA-256(pub)[0:4].
    def fingerprint(public_key)
      Digest::SHA256.digest(public_key).byteslice(0, 4).unpack1('H*')
    end

    def public_key_from_private(private_key)
      x25519(private_key, BASE_POINT)
    end

    # X25519(scalar, u) per RFC 7748 (OpenSSL clamps, masks and reduces). The
    # keys are built from DER: OpenSSL::PKey.new_raw_private_key is missing
    # from older openssl gems. OpenSSL refuses a small-order input with
    # "failed during derivation"; ONLY that refusal becomes 32 zero bytes, so
    # the caller's all-zero check covers both behaviours (spec 5.2). Any other
    # error propagates as the bug it is.
    # +scalar+ is the 32 private bytes or an OpenSSL key from #private_pkey.
    def x25519(scalar, u)
      pkey = scalar.is_a?(OpenSSL::PKey::PKey)
      raise ArgumentError, 'x25519 needs 32-byte inputs' unless (pkey || scalar.bytesize == 32) && u.bytesize == 32

      private_key = pkey ? scalar : private_pkey(scalar)
      public_key = OpenSSL::PKey.read(SPKI_X25519_PREFIX + u.b)
      begin
        private_key.derive(public_key).b
      rescue OpenSSL::PKey::PKeyError => e
        raise unless derivation_refusal?(e)

        ZERO32.dup
      end
    end

    def private_pkey(scalar)
      OpenSSL::PKey.read(PKCS8_X25519_PREFIX + scalar.b)
    end

    # OpenSSL saying the algorithm is unsupported or disallowed (a
    # FIPS-restricted build: "operation not supported for this keytype") is a
    # runtime restriction, not a bad key entry. Any other PKeyError is an
    # unexpected library failure. Neither echoes the library's text.
    PLATFORM_REFUSAL_RE = /not supported|unsupported|disabled|disallowed|not allowed|fips|unknown algorithm|no such algorithm|fetch/i

    def refused_by_openssl
      yield
    rescue OpenSSL::PKey::PKeyError => e
      if e.message.match?(PLATFORM_REFUSAL_RE)
        raise Error.new('unsupported_platform',
                        'OpenSSL refused an X25519 operation in this runtime (for example a FIPS-restricted ' \
                        'build); the key entries were not checked'), cause: nil
      end

      raise Error.new('decrypt_failed', 'unexpected error from the crypto library'), cause: nil
    end

    def derivation_refusal?(error)
      error.is_a?(OpenSSL::PKey::PKeyError) && error.message.include?('failed during derivation')
    end

    # Spec 5.3: salt = E || pub_r (E as transmitted), PRK = HMAC(salt, S),
    # OKM = Expand(PRK, INFO, 44), K = OKM[0:32], N = OKM[32:44]. qf2 (its
    # spec 5.3) passes the X-Wing ciphertext CT for E, the 1216-byte public
    # key and its own +info+.
    def derive(shared, ephemeral_public_key, recipient_public_key, info: HKDF_INFO)
      salt = ephemeral_public_key.b + recipient_public_key.b
      prk = hkdf_extract(salt, shared)
      okm = hkdf_expand(prk, info, OKM_LENGTH)
      { salt: salt, prk: prk, okm: okm, key: okm.byteslice(0, 32), nonce: okm.byteslice(32, 12) }
    end

    # RFC 5869 2.2 Extract, written out from HMAC (not OpenSSL::KDF, which is
    # absent on LibreSSL builds).
    def hkdf_extract(salt, ikm)
      salt = ("\x00".b * 32) if salt.empty?
      OpenSSL::HMAC.digest('SHA256', salt, ikm)
    end

    # RFC 5869 2.3 Expand: T(i) = HMAC(PRK, T(i-1) || info || i).
    def hkdf_expand(prk, info, length)
      raise ArgumentError, 'HKDF length out of range' if length.negative? || length > 255 * 32

      okm = ''.b
      t = ''.b
      i = 1
      while okm.bytesize < length
        t = OpenSSL::HMAC.digest('SHA256', prk, t + info.b + i.chr.b)
        okm << t
        i += 1
      end
      okm.byteslice(0, length)
    end

    # AES-256-GCM open. nil when the tag does not verify; no plaintext is
    # returned before it does.
    def open_gcm(key, nonce, aad, ciphertext_and_tag)
      ciphertext = ciphertext_and_tag.byteslice(0, ciphertext_and_tag.bytesize - TAG_LENGTH)
      tag = ciphertext_and_tag.byteslice(ciphertext_and_tag.bytesize - TAG_LENGTH, TAG_LENGTH)
      cipher = OpenSSL::Cipher.new('aes-256-gcm').decrypt
      cipher.key = key
      cipher.iv = nonce
      cipher.auth_tag = tag
      cipher.auth_data = aad
      # Cipher#update refuses an empty string; the empty plaintext is valid.
      out = ciphertext.empty? ? ''.b : cipher.update(ciphertext)
      out << cipher.final
      out
    rescue OpenSSL::Cipher::CipherError
      nil
    end

    # True when this OpenSSL build does X25519 through OpenSSL::PKey (Ruby
    # 3.1+ with the openssl gem >= 3.0 on OpenSSL 1.1.1+). Checked lazily, at
    # the first secret read, so a build without it never fails at require.
    def x25519_supported?
      return @supported unless @supported.nil?

      @supported =
        begin
          OpenSSL::PKey::PKey.method_defined?(:derive) &&
            fingerprint(public_key_from_private("\x01".b * 32)).match?(FINGERPRINT_RE)
        rescue StandardError
          false
        end
    end

    def ensure_supported!
      return if x25519_supported?

      raise Error.new('unsupported_platform',
                      'reading secrets needs X25519 in OpenSSL::PKey: Ruby >= 3.1 with the openssl gem >= 3.0 ' \
                      'on OpenSSL 1.1.1 or later, with X25519 allowed (a FIPS-restricted OpenSSL refuses it); ' \
                      "this runtime (Ruby #{RUBY_VERSION}, openssl gem #{OpenSSL::VERSION}, " \
                      "#{OpenSSL::OPENSSL_LIBRARY_VERSION}) cannot. The key entries were not checked")
    end

    def missing_detail(name, needed)
      return "this runtime has no #{shown_keyset(name)}" if needed.nil?

      "value is encrypted to #{shown_keyset(name)} fingerprint #{needed}; this runtime has no #{shown_keyset(name)}"
    end

    # A keyset name as error text shows it: a valid name truncated to 64
    # characters; anything else only by its length (never its content).
    def shown_keyset(name)
      text = name.to_s.b
      return "<invalid keyset name, #{text.bytesize} bytes>" unless text.match?(KEYSET_NAME_RE)
      return text if text.bytesize <= 64

      "#{text.byteslice(0, 64)}..."
    end
  end
end
