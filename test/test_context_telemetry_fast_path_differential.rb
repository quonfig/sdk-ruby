# frozen_string_literal: true

require 'test_helper'

# Differential test for the context telemetry fast paths (qfg-hcu43.4):
# ContextShapeAggregator skips a push whose shapes are all recorded already,
# and ExampleContextsAggregator computes a single grouped key without its
# intermediate Arrays. The same sequence of reads runs with the fast paths
# on and off; every flushed telemetry window must be byte-identical. The
# test fails if the fast paths did not actually run often enough to be the
# thing under test.
class TestContextTelemetryFastPathDifferential < Minitest::Test
  class NullConnection
    Response = Struct.new(:status)

    def post(*) = Response.new(200)
  end

  def teardown
    Quonfig::Telemetry::ContextShapeAggregator.fast_path = true
    Quonfig::Telemetry::ExampleContextsAggregator.fast_path = true
  end

  def test_flushed_windows_identical_with_fast_paths_on_and_off
    on_windows, on_counts = run_sequence(fast: true)
    off_windows, off_counts = run_sequence(fast: false)

    assert_equal 4, on_windows.size
    on_windows.zip(off_windows).each_with_index do |(on, off), i|
      refute_nil on, "window #{i} is empty"
      assert_equal off, on, "flushed window #{i} differs between fast path on and off"
    end

    assert_equal [0, 0], off_counts, 'the switch did not turn the fast paths off'
    shape_skips, example_keys = on_counts
    assert_operator shape_skips, :>=, 300, "shape fast path skipped only #{shape_skips} pushes"
    assert_operator example_keys, :>=, 300, "grouped-key fast path ran only #{example_keys} times"
  end

  private

  def run_sequence(fast:)
    Quonfig::Telemetry::ContextShapeAggregator.fast_path = fast
    Quonfig::Telemetry::ExampleContextsAggregator.fast_path = fast
    client, reporter, shapes, examples = build_client
    windows = []

    Timecop.freeze(Time.utc(2026, 12, 9, 12, 0, 0)) do
      # Window 1: repeated contexts, a property added mid-window, a type
      # change for the same property, Symbol keys, a context with no key.
      30.times { |i| reads(client, 'user' => { 'key' => "u#{i % 3}", 'plan' => 'free' }) }
      reads(client, 'user' => { 'key' => 'u1', 'plan' => 'free', 'age' => 30 })
      10.times { reads(client, 'user' => { 'key' => 'u1', 'plan' => 'free', 'age' => 30 }) }
      reads(client, 'user' => { 'key' => 'u1', 'plan' => 'free', 'age' => 'thirty' })
      5.times { reads(client, user: { key: 'u9', plan: :pro, score: 1.5, beta: true, tags: %w[a b] }) }
      5.times { reads(client, 'device' => { 'os' => 'ios' }) }
      windows << flush(reporter)

      # Window 2: the same contexts again must be recorded again.
      10.times { |i| reads(client, 'user' => { 'key' => "u#{i % 2}", 'plan' => 'free' }) }
      reads(client, user: { key: 'u9', plan: :pro, score: 1.5, beta: true, tags: %w[a b] })
      windows << flush(reporter)

      # Window 3: two keyed contexts (grouped key joins both), a keyed
      # context replacing the global one, an empty-string key, a bound
      # client, a nil value.
      5.times { reads(client, 'user' => { 'key' => 'u1' }, 'team' => { 'key' => 't1' }) }
      5.times { reads(client, 'app' => { 'key' => 'other-app' }) }
      3.times { reads(client, 'user' => { 'key' => '', 'plan' => 'free' }) }
      bound = client.with_context('user' => { 'key' => 'b1', 'plan' => 'team' })
      5.times { bound.get_string('cfg.string') }
      3.times { reads(client, 'user' => { 'key' => 'u2', 'nothing' => nil }) }
      windows << flush(reporter)

      # Window 4: Time moves on past the example rate limit.
      Timecop.freeze(Time.utc(2026, 12, 9, 13, 30, 0)) do
        10.times { |i| reads(client, 'user' => { 'key' => "u#{i % 3}", 'plan' => 'free' }) }
        windows << flush(reporter)
      end
    end

    [windows, [shapes.fast_path_skips, examples.fast_path_keys]]
  end

  def reads(client, context)
    client.get_bool('flag.targeted', context: context)
    client.get_string('cfg.string', context: context)
    client.get_string('log-level.app', context: context)
    client.get_bool_details('flag.targeted', context: context)
  end

  def flush(reporter)
    reporter.send(:serialize_window)
  end

  def build_client
    store = Quonfig::ConfigStore.new
    store.set('flag.targeted', config('flag.targeted', 'feature_flag', 'bool', true, false,
                                      [{ 'propertyName' => 'user.key', 'operator' => 'PROP_IS_ONE_OF',
                                         'valueToMatch' => { 'type' => 'string_list', 'value' => %w[u1 b1] } }]))
    store.set('cfg.string', config('cfg.string', 'config', 'string', 'hit', 'miss',
                                   [{ 'propertyName' => 'user.plan', 'operator' => 'PROP_IS_ONE_OF',
                                      'valueToMatch' => { 'type' => 'string_list', 'value' => %w[team] } }]))
    store.set('log-level.app', config('log-level.app', 'log_level', 'log_level', 'DEBUG', 'INFO',
                                      [{ 'propertyName' => 'user.age', 'operator' => 'PROP_GREATER_THAN',
                                         'valueToMatch' => { 'type' => 'int', 'value' => 18 } }]))

    options = Quonfig::Options.new(global_context: { 'app' => { 'key' => 'api', 'role' => 'primary' } },
                                   enable_quonfig_user_context: false)
    client = Quonfig::Client.new(options, store: store)

    shapes = Quonfig::Telemetry::ContextShapeAggregator.new(max_shapes: 1000)
    examples = Quonfig::Telemetry::ExampleContextsAggregator.new(max_contexts: 1000)
    summaries = Quonfig::Telemetry::EvaluationSummariesAggregator.new(max_keys: 1000)
    reporter_options = Quonfig::Options.new(
      sdk_key: 'qf_sk_dev_abc_deadbeef',
      environment: 'development',
      api_urls: ['https://primary.example.com'],
      enable_sse: false,
      enable_polling: false,
      on_init_failure: Quonfig::Options::ON_INITIALIZATION_FAILURE::CONTINUE
    ).tap { |o| o.instance_variable_set(:@telemetry_destination, 'https://t.example.com') }
    reporter = Quonfig::Telemetry::TelemetryReporter.new(
      options: reporter_options,
      instance_hash: 'differential-instance',
      context_shape_aggregator: shapes,
      example_contexts_aggregator: examples,
      evaluation_summaries_aggregator: summaries,
      http_connection: NullConnection.new
    )
    client.instance_variable_set(:@telemetry_reporter, reporter)
    [client, reporter, shapes, examples]
  end

  def config(key, type, value_type, hit, miss, criteria)
    {
      'id' => "id-#{key}",
      'key' => key,
      'type' => type,
      'valueType' => value_type,
      'sendToClientSdk' => false,
      'default' => {
        'rules' => [
          { 'criteria' => criteria, 'value' => { 'type' => value_type, 'value' => hit } },
          { 'criteria' => [{ 'operator' => 'ALWAYS_TRUE' }], 'value' => { 'type' => value_type, 'value' => miss } }
        ]
      },
      'environment' => nil
    }
  end
end
