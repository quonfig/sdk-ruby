# frozen_string_literal: true

require 'json'

# The qf2 known-answer vectors (qf2 spec section 14), read from the sibling
# integration-test-data checkout CI uses. TEST KEYS ONLY; nothing is copied
# into this repo.
module Qf2Vectors
  PATH = File.expand_path('../../../integration-test-data/tests/secrets/qf2-vectors.json', __dir__)

  def self.load
    @load ||= begin
      unless File.exist?(PATH)
        raise "[qf2 tests] vectors not found at #{PATH}: clone quonfig/integration-test-data " \
              'as a sibling of sdk-ruby (CI checks it out there).'
      end

      JSON.parse(File.read(PATH, encoding: 'UTF-8'))
    end
  end

  # Tests that need X-Wing call this first. On a runtime without it (qf2 spec
  # 9.4) they skip, unless QUONFIG_REQUIRE_XWING is set: the CI job that runs
  # on an X-Wing-capable Ruby sets it, so a broken probe there fails loudly
  # instead of skipping the whole qf2 suite.
  def self.require_xwing!(test)
    return if Quonfig::Qf2.xwing_supported?

    message = "X-Wing not available here (#{Quonfig::Qf2.runtime_description}); " \
              'qf2 needs the openssl gem >= 4.1 on OpenSSL >= 3.5'
    test.flunk(message) if ENV['QUONFIG_REQUIRE_XWING'].to_s != ''
    test.skip(message)
  end
end
