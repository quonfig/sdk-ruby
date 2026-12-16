# frozen_string_literal: true

# AUTO-GENERATED from integration-test-data/tests/eval-qf2/secrets_qf2.yaml.
# Regenerate with:
#   cd integration-test-data/generators && npm run generate -- --target=ruby --with=qf2
# Source: integration-test-data/generators/src/targets/ruby.ts
# Do NOT edit by hand — changes will be overwritten.

require 'digest'
require 'test_helper'
require 'integration/test_helpers'

class TestSecretsQf2 < Minitest::Test
  def qf1_test_keyset(*labels)
    labels.map do |label|
      digest = Digest::SHA256.digest("qf1 test vector private key: #{label}")
      "qf1-priv-#{[digest].pack('m0').tr('+/', '-_').delete('=')}"
    end.join(',')
  end

  def qf2_test_keyset(*labels)
    labels.map do |label|
      next qf1_test_keyset(label) unless label.start_with?('qf2:')

      digest = Digest::SHA256.digest("quonfig qf2 test vector: key #{label.delete_prefix('qf2:')} #0")
      "qf2-priv-#{[digest].pack('m0').tr('+/', '-_').delete('=')}"
    end.join(',')
  end

  # decrypts a qf2 secret on a keyset holding a qf1 and a qf2 key
  def test_decrypts_a_qf2_secret_on_a_keyset_holding_a_qf1_and_a_qf2_key
    if IntegrationTestHelpers.xwing_available?
      IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
        client = IntegrationTestHelpers.build_client
        actual = client.get_string('qf2.secret.mixed', default: 'DEFAULT')
        assert_equal 'sk_test_mixed_keyset_value', actual, 'client.get_string(qf2.secret.mixed, default: DEFAULT)'
        IntegrationTestHelpers.acknowledge_expected_warnings
      end
    else
      IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
        client = IntegrationTestHelpers.build_client
        actual = client.get_string('qf2.secret.mixed', default: 'DEFAULT')
        assert_equal 'DEFAULT', actual, 'client.get_string(qf2.secret.mixed, default: DEFAULT)'
        IntegrationTestHelpers.acknowledge_expected_warnings
      end
    end
  end

  # decrypts a qf1 secret on a keyset that also holds a qf2 key, on every runtime
  def test_decrypts_a_qf1_secret_on_a_keyset_that_also_holds_a_qf2_key_on_every_runtime
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client
      actual = client.get_string('qf2.secret.mixed.legacy', default: 'DEFAULT')
      assert_equal 'qf1 value, mixed keyset', actual, 'client.get_string(qf2.secret.mixed.legacy, default: DEFAULT)'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # qf2 secret whose fingerprint names the keyset's qf1 key returns the default
  def test_qf2_secret_whose_fingerprint_names_the_keyset_s_qf1_key_returns_the_default
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client
      actual = client.get_string('qf2.secret.names.legacy', default: 'DEFAULT')
      assert_equal 'DEFAULT', actual, 'client.get_string(qf2.secret.names.legacy, default: DEFAULT)'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # qf1 secret whose fingerprint names the keyset's qf2 key returns the default
  def test_qf1_secret_whose_fingerprint_names_the_keyset_s_qf2_key_returns_the_default
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client
      actual = client.get_string('qf2.secret.legacy.names.pq', default: 'DEFAULT')
      assert_equal 'DEFAULT', actual, 'client.get_string(qf2.secret.legacy.names.pq, default: DEFAULT)'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # qf2 secret on a keyset that holds only a qf1 key returns the default
  def test_qf2_secret_on_a_keyset_that_holds_only_a_qf1_key_returns_the_default
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client
      actual = client.get_string('qf2.secret.keyset.legacy.only', default: 'DEFAULT')
      assert_equal 'DEFAULT', actual, 'client.get_string(qf2.secret.keyset.legacy.only, default: DEFAULT)'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # secret in a later format (qf3) returns the default
  def test_secret_in_a_later_format_qf3_returns_the_default
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client
      actual = client.get_string('qf2.secret.future.version', default: 'DEFAULT')
      assert_equal 'DEFAULT', actual, 'client.get_string(qf2.secret.future.version, default: DEFAULT)'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # qf2 secret whose X25519 ciphertext has the top bit set is refused
  def test_qf2_secret_whose_x25519_ciphertext_has_the_top_bit_set_is_refused
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_MIXED' => qf2_test_keyset('QUONFIG_KEYSET_TEST/1', 'qf2:QUONFIG_KEYSET_TEST_MIXED key 2'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client
      actual = client.get_string('qf2.secret.kem.top.bit', default: 'DEFAULT')
      assert_equal 'DEFAULT', actual, 'client.get_string(qf2.secret.kem.top.bit, default: DEFAULT)'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end
end
