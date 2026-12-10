# frozen_string_literal: true

# AUTO-GENERATED from integration-test-data/tests/eval/get_or_raise.yaml.
# Regenerate with:
#   cd integration-test-data/generators && npm run generate -- --target=ruby
# Source: integration-test-data/generators/src/targets/ruby.ts
# Do NOT edit by hand — changes will be overwritten.

require 'digest'
require 'test_helper'
require 'integration/test_helpers'
require 'stringio'
require 'webrick'

class TestGetOrRaise < Minitest::Test
  def qf1_test_keyset(*labels)
    labels.map do |label|
      digest = Digest::SHA256.digest("qf1 test vector private key: #{label}")
      "qf1-priv-#{[digest].pack('m0').tr('+/', '-_').delete('=')}"
    end.join(',')
  end

  def init_failure_client(on_init_failure, api_urls, api_statuses, api_body, init_timeout_ms)
    servers = []
    unless api_statuses.empty?
      fixed_urls = api_urls
      api_urls = api_statuses.each_with_index.map do |status, i|
        next fixed_urls[i] if status.zero?

        server = WEBrick::HTTPServer.new(Port: 0, Logger: WEBrick::Log.new(StringIO.new), AccessLog: [])
        server.mount_proc('/') do |_req, res|
          res.status = status
          res.body = api_body unless api_body.nil?
        end
        Thread.new { server.start }
        servers << server
        "http://127.0.0.1:#{server.config[:Port]}"
      end
    end
    opts = { sdk_key: 'itd-init-failure', api_urls: api_urls, init_timeout_ms: init_timeout_ms,
             enable_sse: false, enable_polling: false, enable_quonfig_user_context: false,
             context_upload_mode: :none, collect_evaluation_summaries: false }
    opts[:on_init_failure] = on_init_failure unless on_init_failure.nil?
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    client = nil
    err = nil
    begin
      client = Quonfig::Client.new(**opts)
    rescue StandardError => e
      err = e
    end
    elapsed_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000
    [client, err, elapsed_ms, servers]
  end

  # get_or_raise can raise an error if value not found
  def test_get_or_raise_can_raise_an_error_if_value_not_found
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_string('my-missing-key') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # get_or_raise returns a default value instead of raising
  def test_get_or_raise_returns_a_default_value_instead_of_raising
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    actual = client.get_string('my-missing-key', default: 'DEFAULT')
    assert_equal 'DEFAULT', actual, 'client.get_string(my-missing-key, default: DEFAULT)'
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # init fails by default when every delivery leg refuses the connection
  def test_init_fails_by_default_when_every_delivery_leg_refuses_the_connection
    client, err, elapsed_ms, servers = init_failure_client(nil, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 0)
    refute_nil err, 'Client.new must raise (on_init_failure default = fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unavailable, not the init timeout'
    assert_equal :unavailable, err.reason
    assert_operator elapsed_ms, :<, 8000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with on_init_failure fail raises the init timeout when every delivery leg hangs
  def test_init_with_on_init_failure_fail_raises_the_init_timeout_when_every_delivery_leg_hangs
    client, err, elapsed_ms, servers = init_failure_client(:fail, ['http://192.0.2.1:8001', 'http://192.0.2.1:8002'], [], nil, 200)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    assert_kind_of Quonfig::Errors::InitializationTimeoutError, err
    assert_equal :timeout, err.reason
    assert_operator elapsed_ms, :<, 2000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with on_init_failure fail raises at once when every delivery leg answers 401
  def test_init_with_on_init_failure_fail_raises_at_once_when_every_delivery_leg_answers_401
    client, err, elapsed_ms, servers = init_failure_client(:fail, [], [401, 401], nil, 8000)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unauthorized, not the init timeout'
    assert_equal :unauthorized, err.reason
    assert_operator elapsed_ms, :<, 4000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # get_or_raise returns the default after init continues past refused delivery legs
  def test_get_or_raise_returns_the_default_after_init_continues_past_refused_delivery_legs
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    actual = client.get_string('any-key', default: 'DEFAULT')
    assert_equal 'DEFAULT', actual, 'client.get_string(any-key, default: DEFAULT)'
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # get_or_raise raises missing_default after init continues past refused delivery legs
  def test_get_or_raise_raises_missing_default_after_init_continues_past_refused_delivery_legs
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_string('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # deprecated on_init_failure raise behaves as fail when every delivery leg refuses the connection
  def test_deprecated_on_init_failure_raise_behaves_as_fail_when_every_delivery_leg_refuses_the_connection
    client, err, elapsed_ms, servers = init_failure_client(:raise, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 0)
    refute_nil err, 'Client.new must raise (on_init_failure raise)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unavailable, not the init timeout'
    assert_equal :unavailable, err.reason
    assert_operator elapsed_ms, :<, 8000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # deprecated on_init_failure return behaves as continue when every delivery leg refuses the connection
  def test_deprecated_on_init_failure_return_behaves_as_continue_when_every_delivery_leg_refuses_the_connection
    client, err, _elapsed_ms, servers = init_failure_client(:return, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_string('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready STRING details report PROVIDER_NOT_READY
  def test_pre_ready_string_details_report_provider_not_ready
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    details = client.get_string_details('any-key')
    assert_equal 'ERROR', details.reason
    assert_equal 'PROVIDER_NOT_READY', details.error_code
    assert_nil details.value
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready INT details report PROVIDER_NOT_READY
  def test_pre_ready_int_details_report_provider_not_ready
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    details = client.get_int_details('any-key')
    assert_equal 'ERROR', details.reason
    assert_equal 'PROVIDER_NOT_READY', details.error_code
    assert_nil details.value
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready DOUBLE details report PROVIDER_NOT_READY
  def test_pre_ready_double_details_report_provider_not_ready
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    details = client.get_float_details('any-key')
    assert_equal 'ERROR', details.reason
    assert_equal 'PROVIDER_NOT_READY', details.error_code
    assert_nil details.value
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready BOOLEAN details report PROVIDER_NOT_READY
  def test_pre_ready_boolean_details_report_provider_not_ready
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    details = client.get_bool_details('any-key')
    assert_equal 'ERROR', details.reason
    assert_equal 'PROVIDER_NOT_READY', details.error_code
    assert_nil details.value
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready STRING_LIST details report PROVIDER_NOT_READY
  def test_pre_ready_string_list_details_report_provider_not_ready
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    details = client.get_string_list_details('any-key')
    assert_equal 'ERROR', details.reason
    assert_equal 'PROVIDER_NOT_READY', details.error_code
    assert_nil details.value
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready JSON details report PROVIDER_NOT_READY
  def test_pre_ready_json_details_report_provider_not_ready
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    details = client.get_json_details('any-key')
    assert_equal 'ERROR', details.reason
    assert_equal 'PROVIDER_NOT_READY', details.error_code
    assert_nil details.value
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready enabled returns false
  def test_pre_ready_enabled_returns_false
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    actual = client.enabled?('any-flag')
    assert_equal false, actual, 'client.enabled?(any-flag)'
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready INT get_or_raise raises missing_default
  def test_pre_ready_int_get_or_raise_raises_missing_default
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_int('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready DOUBLE get_or_raise raises missing_default
  def test_pre_ready_double_get_or_raise_raises_missing_default
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_float('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready BOOLEAN get_or_raise raises missing_default
  def test_pre_ready_boolean_get_or_raise_raises_missing_default
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_bool('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready STRING_LIST get_or_raise raises missing_default
  def test_pre_ready_string_list_get_or_raise_raises_missing_default
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_string_list('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready DURATION get_or_raise raises missing_default
  def test_pre_ready_duration_get_or_raise_raises_missing_default
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_duration('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # pre-ready JSON get_or_raise raises missing_default
  def test_pre_ready_json_get_or_raise_raises_missing_default
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 500)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    assert_raises(Quonfig::Errors::MissingDefaultError) { client.get_json('any-key') }
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with on_init_failure fail raises at once when every delivery leg answers 404
  def test_init_with_on_init_failure_fail_raises_at_once_when_every_delivery_leg_answers_404
    client, err, elapsed_ms, servers = init_failure_client(:fail, [], [404, 404], nil, 8000)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unauthorized, not the init timeout'
    assert_equal :unauthorized, err.reason
    assert_operator elapsed_ms, :<, 4000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with on_init_failure fail raises at once when every delivery leg answers 410
  def test_init_with_on_init_failure_fail_raises_at_once_when_every_delivery_leg_answers_410
    client, err, elapsed_ms, servers = init_failure_client(:fail, [], [410, 410], nil, 8000)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unauthorized, not the init timeout'
    assert_equal :unauthorized, err.reason
    assert_operator elapsed_ms, :<, 4000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with on_init_failure fail raises unavailable after one attempt when only the primary answers 401 and the secondary 503
  def test_init_with_on_init_failure_fail_raises_unavailable_after_one_attempt_when_only_the_primary_answers_401_and_the_secondary_503
    client, err, elapsed_ms, servers = init_failure_client(:fail, [], [401, 503], nil, 0)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unavailable, not the init timeout'
    assert_equal :unavailable, err.reason
    assert_operator elapsed_ms, :<, 5000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with on_init_failure fail raises unavailable at the deadline when the primary answers 401 and the secondary hangs
  def test_init_with_on_init_failure_fail_raises_unavailable_at_the_deadline_when_the_primary_answers_401_and_the_secondary_hangs
    client, err, elapsed_ms, servers = init_failure_client(:fail, ['', 'http://192.0.2.1:8002'], [401, 0], nil, 9000)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unavailable, not the init timeout'
    assert_equal :unavailable, err.reason
    assert_operator elapsed_ms, :<, 12_000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with init_timeout_ms 0 and on_init_failure fail raises after one attempt when every delivery leg refuses the connection
  def test_init_with_init_timeout_ms_0_and_on_init_failure_fail_raises_after_one_attempt_when_every_delivery_leg_refuses_the_connection
    client, err, elapsed_ms, servers = init_failure_client(:fail, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 0)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unavailable, not the init timeout'
    assert_equal :unavailable, err.reason
    assert_operator elapsed_ms, :<, 8000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # get_or_raise returns the default after init with init_timeout_ms 0 continues past refused delivery legs
  def test_get_or_raise_returns_the_default_after_init_with_init_timeout_ms_0_continues_past_refused_delivery_legs
    client, err, _elapsed_ms, servers = init_failure_client(:continue, ['http://127.0.0.1:1', 'http://127.0.0.1:2'], [], nil, 0)
    assert_nil err, 'on_init_failure continue: Client.new must return'
    refute_nil client
    actual = client.get_string('any-key', default: 'DEFAULT')
    assert_equal 'DEFAULT', actual, 'client.get_string(any-key, default: DEFAULT)'
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init with on_init_failure fail raises the init timeout when every delivery leg hangs past its per-leg abort
  def test_init_with_on_init_failure_fail_raises_the_init_timeout_when_every_delivery_leg_hangs_past_its_per_leg_abort
    client, err, elapsed_ms, servers = init_failure_client(:fail, ['http://192.0.2.1:8001', 'http://192.0.2.1:8002'], [], nil, 10_000)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    assert_kind_of Quonfig::Errors::InitializationTimeoutError, err
    assert_equal :timeout, err.reason
    assert_operator elapsed_ms, :<, 14_000
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init error never carries the userinfo of a delivery URL
  def test_init_error_never_carries_the_userinfo_of_a_delivery_url
    client, err, elapsed_ms, servers = init_failure_client(:fail, ['http://qfguser:qfgsecret@127.0.0.1:1', 'http://qfguser:qfgsecret@127.0.0.1:2'], [], nil, 0)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unavailable, not the init timeout'
    assert_equal :unavailable, err.reason
    assert_operator elapsed_ms, :<, 8000
    chain = []
    e = err
    while e && !chain.include?(e)
      chain << e
      e = e.cause
    end
    chain.each do |link|
      refute_includes link.message, 'qfgsecret'
      refute_includes link.message, 'qfguser'
    end
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # init error never carries an upstream response body
  def test_init_error_never_carries_an_upstream_response_body
    client, err, elapsed_ms, servers = init_failure_client(:fail, [], [503, 503], 'upstream exploded: qfg-upstream-body-marker', 0)
    refute_nil err, 'Client.new must raise (on_init_failure fail)'
    assert_nil client, 'on_init_failure fail returns no client'
    assert_kind_of Quonfig::Errors::InitializationError, err
    refute_kind_of Quonfig::Errors::InitializationTimeoutError, err, 'reason unavailable, not the init timeout'
    assert_equal :unavailable, err.reason
    assert_operator elapsed_ms, :<, 5000
    chain = []
    e = err
    while e && !chain.include?(e)
      chain << e
      e = e.cause
    end
    chain.each do |link|
      refute_includes link.message, 'qfg-upstream-body-marker'
    end
    $logs = nil
  ensure
    client&.stop
    servers&.each(&:shutdown)
  end

  # raises an error if a config is provided by a missing environment variable
  def test_raises_an_error_if_a_config_is_provided_by_a_missing_environment_variable
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::MissingEnvVarError) { client.get_string('provided.by.missing.env.var') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # raises an error if a weighted variant is provided by a missing environment variable
  def test_raises_an_error_if_a_weighted_variant_is_provided_by_a_missing_environment_variable
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::MissingEnvVarError) { client.get_string('weighted.variant.provided.missing', context: { 'user' => { 'tracking_id' => '92a202f2' } }) }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # get_or_raise on a weighted ENV_VAR variant returns the env var coerced to int
  def test_get_or_raise_on_a_weighted_env_var_variant_returns_the_env_var_coerced_to_int
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    actual = client.get_int('weighted.variant.provided.int', context: { 'user' => { 'tracking_id' => '92a202f2' } })
    assert_equal 1234, actual, 'client.get_int(weighted.variant.provided.int, context: { user => { tracking_id => 92a202f2 } })'
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # raises an error if an env-var-provided config cannot be coerced to configured type
  def test_raises_an_error_if_an_env_var_provided_config_cannot_be_coerced_to_configured_type
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_int('provided.not.a.number') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # coercion error for an int env var names the variable and never its value
  def test_coercion_error_for_an_int_env_var_names_the_variable_and_never_its_value
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_SECRET_ENV' => 'postgres://admin:hunter2@db' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_int('provided.secret.not.an.int') }
      assert_includes error.message, 'environment variable "QUONFIG_ITD_SECRET_ENV" cannot be converted to int for config "provided.secret.not.an.int"'
      refute_includes error.message, 'hunter2'
      refute_includes error.message, 'postgres://'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # coercion error for a double env var names the variable and never its value
  def test_coercion_error_for_a_double_env_var_names_the_variable_and_never_its_value
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_SECRET_ENV' => 'postgres://admin:hunter2@db' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_float('provided.secret.not.a.double') }
      assert_includes error.message, 'environment variable "QUONFIG_ITD_SECRET_ENV" cannot be converted to double for config "provided.secret.not.a.double"'
      refute_includes error.message, 'hunter2'
      refute_includes error.message, 'postgres://'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # get_or_raise decrypts a qf1 secret
  def test_get_or_raise_decrypts_a_qf1_secret
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      actual = client.get_string('qf1.secret.short')
      assert_equal 'hello', actual, 'client.get_string(qf1.secret.short)'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises unable_to_decrypt for a qf1 secret on a keyset the environment does not hold
  def test_raises_unable_to_decrypt_for_a_qf1_secret_on_a_keyset_the_environment_does_not_hold
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::DecryptionError) { client.get_string('qf1.secret.keyset.missing') }
      refute_includes error.message, 'qf1-priv-'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises unable_to_decrypt for a qf1 secret whose fingerprint is not held
  def test_raises_unable_to_decrypt_for_a_qf1_secret_whose_fingerprint_is_not_held
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::DecryptionError) { client.get_string('qf1.secret.key.not.held') }
      refute_includes error.message, 'qf1-priv-'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises unable_to_decrypt for a qf1 secret held only under another keyset
  def test_raises_unable_to_decrypt_for_a_qf1_secret_held_only_under_another_keyset
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::DecryptionError) { client.get_string('qf1.secret.cross.keyset') }
      refute_includes error.message, 'qf1-priv-'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises unable_to_decrypt for a qf1 secret with a tampered header
  def test_raises_unable_to_decrypt_for_a_qf1_secret_with_a_tampered_header
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::DecryptionError) { client.get_string('qf1.secret.tampered.header') }
      refute_includes error.message, 'qf1-priv-'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises unable_to_decrypt for a qf1 secret whose keyset name is invalid even when that env var holds its key
  def test_raises_unable_to_decrypt_for_a_qf1_secret_whose_keyset_name_is_invalid_even_when_that_env_var_holds_its_key
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::DecryptionError) { client.get_string('qf1.secret.keyset.name.invalid') }
      refute_includes error.message, 'qf1-priv-'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises unable_to_decrypt for a qf1 secret with a trailing colon
  def test_raises_unable_to_decrypt_for_a_qf1_secret_with_a_trailing_colon
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::DecryptionError) { client.get_string('qf1.secret.trailing.colon') }
      refute_includes error.message, 'qf1-priv-'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises unable_to_decrypt for a qf1 secret whose shared secret is all zero
  def test_raises_unable_to_decrypt_for_a_qf1_secret_whose_shared_secret_is_all_zero
    IntegrationTestHelpers.with_env({ 'QUONFIG_KEYSET' => qf1_test_keyset('QUONFIG_KEYSET/1'), 'QUONFIG_KEYSETX' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST' => qf1_test_keyset('QUONFIG_KEYSET_TEST/1'), 'QUONFIG_KEYSET_TEST_PROD' => qf1_test_keyset('QUONFIG_KEYSET_TEST_PROD/new', 'QUONFIG_KEYSET_TEST_PROD/old') }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      error = assert_raises(Quonfig::Errors::DecryptionError) { client.get_string('qf1.secret.low.order.ephemeral') }
      refute_includes error.message, 'qf1-priv-'
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises an error if an env-var-provided duration 30s cannot be coerced
  def test_raises_an_error_if_an_env_var_provided_duration_30s_cannot_be_coerced
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_DURATION_30S' => '30s' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('provided.duration.malformed.30s') }
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises an error if an env-var-provided duration PT0.5H cannot be coerced
  def test_raises_an_error_if_an_env_var_provided_duration_pt0_5h_cannot_be_coerced
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_DURATION_PT0_5H' => 'PT0.5H' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('provided.duration.malformed.PT0.5H') }
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises an error if an env-var-provided duration P1DT cannot be coerced
  def test_raises_an_error_if_an_env_var_provided_duration_p1dt_cannot_be_coerced
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_DURATION_P1DT' => 'P1DT' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('provided.duration.malformed.P1DT') }
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises an error if an env-var-provided duration garbage cannot be coerced
  def test_raises_an_error_if_an_env_var_provided_duration_garbage_cannot_be_coerced
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_DURATION_GARBAGE' => 'garbage' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('provided.duration.malformed.garbage') }
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # raises an error if a stored duration 30s cannot be coerced
  def test_raises_an_error_if_a_stored_duration_30s_cannot_be_coerced
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('test.duration.malformed.30s') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # raises an error if a stored duration PT0.5H cannot be coerced
  def test_raises_an_error_if_a_stored_duration_pt0_5h_cannot_be_coerced
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('test.duration.malformed.PT0.5H') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # raises an error if a stored duration P1DT cannot be coerced
  def test_raises_an_error_if_a_stored_duration_p1dt_cannot_be_coerced
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('test.duration.malformed.P1DT') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # raises an error if a stored duration garbage cannot be coerced
  def test_raises_an_error_if_a_stored_duration_garbage_cannot_be_coerced
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('test.duration.malformed.garbage') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # raises an error if a stored duration empty cannot be coerced
  def test_raises_an_error_if_a_stored_duration_empty_cannot_be_coerced
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_duration('test.duration.malformed.empty') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING get_or_raise on stored int raises type_mismatch
  def test_string_get_or_raise_on_stored_int_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string('getter.contract.int') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING get_or_raise on stored double raises type_mismatch
  def test_string_get_or_raise_on_stored_double_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string('getter.contract.double') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING get_or_raise on stored bool raises type_mismatch
  def test_string_get_or_raise_on_stored_bool_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string('getter.contract.bool') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING get_or_raise on stored string_list raises type_mismatch
  def test_string_get_or_raise_on_stored_string_list_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string('getter.contract.string_list') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING get_or_raise on stored json raises type_mismatch
  def test_string_get_or_raise_on_stored_json_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string('getter.contract.json') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING get_or_raise on stored duration raises type_mismatch
  def test_string_get_or_raise_on_stored_duration_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string('getter.contract.duration') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored string raises type_mismatch
  def test_int_get_or_raise_on_stored_string_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.string') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored double 3.9 raises type_mismatch
  def test_int_get_or_raise_on_stored_double_3_9_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.double') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored bool raises type_mismatch
  def test_int_get_or_raise_on_stored_bool_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.bool') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored string_list raises type_mismatch
  def test_int_get_or_raise_on_stored_string_list_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.string_list') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored json raises type_mismatch
  def test_int_get_or_raise_on_stored_json_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.json') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored duration raises type_mismatch
  def test_int_get_or_raise_on_stored_duration_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.duration') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored string raises type_mismatch
  def test_double_get_or_raise_on_stored_string_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_float('getter.contract.string') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored bool raises type_mismatch
  def test_double_get_or_raise_on_stored_bool_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_float('getter.contract.bool') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored string_list raises type_mismatch
  def test_double_get_or_raise_on_stored_string_list_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_float('getter.contract.string_list') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored json raises type_mismatch
  def test_double_get_or_raise_on_stored_json_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_float('getter.contract.json') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored duration raises type_mismatch
  def test_double_get_or_raise_on_stored_duration_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_float('getter.contract.duration') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored string raises type_mismatch
  def test_boolean_get_or_raise_on_stored_string_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.string') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored int raises type_mismatch
  def test_boolean_get_or_raise_on_stored_int_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.int') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored double raises type_mismatch
  def test_boolean_get_or_raise_on_stored_double_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.double') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored string_list raises type_mismatch
  def test_boolean_get_or_raise_on_stored_string_list_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.string_list') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored json raises type_mismatch
  def test_boolean_get_or_raise_on_stored_json_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.json') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored duration raises type_mismatch
  def test_boolean_get_or_raise_on_stored_duration_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.duration') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING_LIST get_or_raise on stored string raises type_mismatch
  def test_string_list_get_or_raise_on_stored_string_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string_list('getter.contract.string') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING_LIST get_or_raise on stored int raises type_mismatch
  def test_string_list_get_or_raise_on_stored_int_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string_list('getter.contract.int') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING_LIST get_or_raise on stored double raises type_mismatch
  def test_string_list_get_or_raise_on_stored_double_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string_list('getter.contract.double') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING_LIST get_or_raise on stored bool raises type_mismatch
  def test_string_list_get_or_raise_on_stored_bool_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string_list('getter.contract.bool') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING_LIST get_or_raise on stored json raises type_mismatch
  def test_string_list_get_or_raise_on_stored_json_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string_list('getter.contract.json') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # STRING_LIST get_or_raise on stored duration raises type_mismatch
  def test_string_list_get_or_raise_on_stored_duration_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_string_list('getter.contract.duration') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # JSON get_or_raise on stored string raises type_mismatch
  def test_json_get_or_raise_on_stored_string_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_json('getter.contract.string') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # JSON get_or_raise on stored int raises type_mismatch
  def test_json_get_or_raise_on_stored_int_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_json('getter.contract.int') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # JSON get_or_raise on stored double raises type_mismatch
  def test_json_get_or_raise_on_stored_double_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_json('getter.contract.double') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # JSON get_or_raise on stored bool raises type_mismatch
  def test_json_get_or_raise_on_stored_bool_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_json('getter.contract.bool') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # JSON get_or_raise on stored string_list raises type_mismatch
  def test_json_get_or_raise_on_stored_string_list_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_json('getter.contract.string_list') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # JSON get_or_raise on stored duration raises type_mismatch
  def test_json_get_or_raise_on_stored_duration_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_json('getter.contract.duration') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DURATION get_or_raise on stored string raises type_mismatch
  def test_duration_get_or_raise_on_stored_string_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_duration('getter.contract.string') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DURATION get_or_raise on stored int raises type_mismatch
  def test_duration_get_or_raise_on_stored_int_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_duration('getter.contract.int') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DURATION get_or_raise on stored double raises type_mismatch
  def test_duration_get_or_raise_on_stored_double_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_duration('getter.contract.double') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DURATION get_or_raise on stored bool raises type_mismatch
  def test_duration_get_or_raise_on_stored_bool_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_duration('getter.contract.bool') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DURATION get_or_raise on stored string_list raises type_mismatch
  def test_duration_get_or_raise_on_stored_string_list_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_duration('getter.contract.string_list') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DURATION get_or_raise on stored json raises type_mismatch
  def test_duration_get_or_raise_on_stored_json_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_duration('getter.contract.json') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored string "false" raises type_mismatch
  def test_boolean_get_or_raise_on_stored_string_false_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.string.false') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # BOOLEAN get_or_raise on stored string "true" raises type_mismatch
  def test_boolean_get_or_raise_on_stored_string_true_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_bool('getter.contract.string.true') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored string "3" raises type_mismatch
  def test_int_get_or_raise_on_stored_string_3_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.string.number') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored string "3" raises type_mismatch
  def test_double_get_or_raise_on_stored_string_3_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_float('getter.contract.string.number') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DURATION get_or_raise on stored string "PT1S" raises type_mismatch
  def test_duration_get_or_raise_on_stored_string_pt1s_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_duration('getter.contract.string.duration') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored int 30 returns 30.0
  def test_double_get_or_raise_on_stored_int_30_returns_30_0
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    actual = client.get_float('getter.contract.int')
    assert_equal 30, actual, 'client.get_float(getter.contract.int)'
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored whole double 3.0 returns 3
  def test_int_get_or_raise_on_stored_whole_double_3_0_returns_3
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    actual = client.get_int('getter.contract.double.whole')
    assert_equal 3, actual, 'client.get_int(getter.contract.double.whole)'
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored double 1e300 raises type_mismatch
  def test_int_get_or_raise_on_stored_double_1e300_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.double.huge') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored double 2^53 (outside the safe int range) raises type_mismatch
  def test_int_get_or_raise_on_stored_double_2_53_outside_the_safe_int_range_raises_type_mismatch
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::TypeMismatchError) { client.get_int('getter.contract.double.unsafe') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on stored malformed int "twelve" raises unable_to_coerce_env_var
  def test_int_get_or_raise_on_stored_malformed_int_twelve_raises_unable_to_coerce_env_var
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_int('getter.contract.int.malformed') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # DOUBLE get_or_raise on stored malformed double "abc" raises unable_to_coerce_env_var
  def test_double_get_or_raise_on_stored_malformed_double_abc_raises_unable_to_coerce_env_var
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_float('getter.contract.double.malformed') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end

  # INT get_or_raise on env-var-provided malformed int "twelve" raises unable_to_coerce_env_var
  def test_int_get_or_raise_on_env_var_provided_malformed_int_twelve_raises_unable_to_coerce_env_var
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_GETTER_INT' => 'twelve' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_int('getter.contract.provided.int.malformed') }
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # DOUBLE get_or_raise on env-var-provided malformed double "abc" raises unable_to_coerce_env_var
  def test_double_get_or_raise_on_env_var_provided_malformed_double_abc_raises_unable_to_coerce_env_var
    IntegrationTestHelpers.with_env({ 'QUONFIG_ITD_GETTER_DOUBLE' => 'abc' }) do
      client = IntegrationTestHelpers.build_client(on_no_default: :raise)
      assert_raises(Quonfig::Errors::EnvVarParseError) { client.get_float('getter.contract.provided.double.malformed') }
      IntegrationTestHelpers.acknowledge_expected_warnings
    end
  end

  # BOOLEAN get_or_raise on a missing bool env var raises missing_env_var
  def test_boolean_get_or_raise_on_a_missing_bool_env_var_raises_missing_env_var
    client = IntegrationTestHelpers.build_client(on_no_default: :raise)
    assert_raises(Quonfig::Errors::MissingEnvVarError) { client.get_bool('getter.contract.provided.bool.missing') }
    IntegrationTestHelpers.acknowledge_expected_warnings
  end
end
