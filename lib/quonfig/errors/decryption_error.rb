# frozen_string_literal: true

module Quonfig
  module Errors
    # Raised when a secret cannot be decrypted: every qf1 reader failure
    # (spec classes malformed, unsupported_version, invalid_keyset_name,
    # keyset_missing, keyset_invalid, key_not_held, invalid_ephemeral_key,
    # decrypt_failed).
    #
    # The message names the config key and, for qf1 failures, the class
    # (`qf1 key_not_held: ...`), keyset and fingerprints. It never contains
    # key material, keyset env values, the ciphertext payload or plaintext.
    #
    # Mirrors sdk-python's QuonfigDecryptionError.
    class DecryptionError < Quonfig::Error
      # The reader's error class name (for example "key_not_held"), or nil
      # when the cause carries none. Not tied to a format version, so a later
      # secrets format reports its classes here too.
      attr_reader :code

      # The same value as #code; kept so 2.x code that reads it still works.
      alias qf1_code code

      def initialize(key, cause = nil)
        message = "Decryption failed for config '#{key}'"
        message += ": #{cause}" if cause && !cause.to_s.empty?
        @code = cause.respond_to?(:code) ? cause.code : nil
        super(message)
      end
    end
  end
end
