# frozen_string_literal: true

require 'test_helper'
require 'yaml'

# Allocation guard for the typed-getter read path (qfg-hcu43.4).
#
# Runs the canonical integration-test-data bench/ scenarios through the
# public typed getters of a datadir client, with telemetry off and at default
# settings, and asserts the objects allocated per read
# (GC.stat(:total_allocated_objects) with GC disabled) stay under a ceiling.
# The count is deterministic for a given Ruby minor version, so the ceilings
# are per minor and sit just above what the code needs today. Each count
# includes the per-call context Hashes the test builds inside the loop, the
# way request code does (one Hash per context level).
#
# A ceiling that fails means a change added allocations to every read: find
# them (allocation_stats is in the Gemfile) rather than raising the ceiling.
# MRI only: other engines count differently or not at all.
class TestAllocationGuard < Minitest::Test
  ITD_BENCH_DIR = File.expand_path('../../integration-test-data/bench', __dir__)
  SDK_KEY = '123-production-bench-SDK'
  READS = 1_000

  # [scenario, case] => [ceiling telemetry off, ceiling telemetry default],
  # per Ruby minor. Each ceiling is the measured count plus one: 3.2 and 3.3
  # measured locally (3.2.7, 3.3.10) and in CI (3.2.11, 3.3.13), 3.4 in CI
  # (3.4.12).
  CEILINGS = {
    '3.2' => {
      %w[flag-static static] => [7, 9],
      %w[flag-targeted listed] => [14, 19],
      %w[flag-targeted segment] => [19, 24],
      %w[flag-targeted rollout-in] => [33, 38],
      %w[flag-targeted rollout-out] => [33, 38],
      %w[flag-targeted default] => [19, 24],
      %w[log-level a] => [19, 22],
      %w[log-level b] => [19, 22],
      %w[log-level c] => [28, 31],
      %w[log-level d] => [19, 22],
      %w[miss miss] => [5, 5]
    }.freeze,
    '3.3' => {
      %w[flag-static static] => [8, 10],
      %w[flag-targeted listed] => [15, 20],
      %w[flag-targeted segment] => [20, 25],
      %w[flag-targeted rollout-in] => [33, 38],
      %w[flag-targeted rollout-out] => [33, 38],
      %w[flag-targeted default] => [20, 25],
      %w[log-level a] => [20, 23],
      %w[log-level b] => [20, 23],
      %w[log-level c] => [29, 32],
      %w[log-level d] => [20, 23],
      %w[miss miss] => [6, 6]
    }.freeze,
    '3.4' => {
      %w[flag-static static] => [6, 8],
      %w[flag-targeted listed] => [13, 18],
      %w[flag-targeted segment] => [17, 22],
      %w[flag-targeted rollout-in] => [29, 34],
      %w[flag-targeted rollout-out] => [29, 34],
      %w[flag-targeted default] => [17, 22],
      %w[log-level a] => [17, 20],
      %w[log-level b] => [17, 20],
      %w[log-level c] => [25, 28],
      %w[log-level d] => [17, 20],
      %w[miss miss] => [5, 5]
    }.freeze
  }.freeze

  def setup
    skip 'allocation counts are only meaningful on MRI' unless RUBY_ENGINE == 'ruby'

    @ceilings = CEILINGS[RUBY_VERSION[/\A\d+\.\d+/]]
    skip "no allocation ceilings recorded for Ruby #{RUBY_VERSION}" if @ceilings.nil?

    unless File.exist?(File.join(ITD_BENCH_DIR, 'scenarios.yaml'))
      raise "[allocation guard] #{ITD_BENCH_DIR} not found: clone quonfig/integration-test-data " \
            '(the tag pinned in .github/workflows/test.yaml) as a sibling of sdk-ruby.'
    end

    @spec = YAML.safe_load_file(File.join(ITD_BENCH_DIR, 'scenarios.yaml'))
    @sink = QuonfigTestSupport::TelemetryCountSink.start
  end

  def teardown
    @sink&.stop
  end

  def test_telemetry_off_reads_stay_under_ceiling
    check(:off)
  end

  def test_telemetry_default_reads_stay_under_ceiling
    check(:default)
  end

  private

  def check(telemetry)
    column = telemetry == :off ? 0 : 1
    measured = {}
    @spec['scenarios'].each do |scenario|
      client = build_client(scenario, telemetry)
      begin
        refute_nil client.telemetry_reporter, 'telemetry default must run the reporter' if telemetry == :default
        scenario['cases'].each do |kase|
          ceiling = @ceilings.fetch([scenario['id'], kase['id']])[column]
          per_read = allocations_per_read(reader(client, scenario, kase))
          measured[[scenario['id'], kase['id']]] = per_read
          assert_operator per_read, :<=, ceiling,
                          "#{scenario['id']}/#{kase['id']} telemetry #{telemetry}: #{per_read} objects per read " \
                          "(ceiling #{ceiling} on Ruby #{RUBY_VERSION})"
        end
      ensure
        client.stop
      end
    end
    $stdout.puts "\n[allocation guard] Ruby #{RUBY_VERSION} telemetry #{telemetry}: " \
                 "#{measured.map { |(s, c), n| "#{s}/#{c}=#{n}" }.join(' ')}"
  end

  def build_client(scenario, telemetry)
    opts = {
      datadir: File.join(ITD_BENCH_DIR, @spec.fetch('workspace')),
      environment: @spec.fetch('environment'),
      enable_quonfig_user_context: false,
      # The reporter thread must not tick inside a measured window.
      collect_sync_interval: 3600
    }
    opts[:global_context] = scenario['global_context'] if scenario['global_context']
    if telemetry == :off
      opts.merge!(sdk_key: nil, context_upload_mode: :none, collect_evaluation_summaries: false)
    else
      opts.merge!(sdk_key: SDK_KEY, telemetry_url: @sink.url)
    end
    Quonfig::Client.new(**opts)
  end

  # A fresh nested context Hash per read, as request middleware builds it.
  def reader(client, scenario, kase)
    key = scenario.fetch('key')
    getter = scenario['getter'] == 'bool' ? :get_bool : :get_string
    return -> { client.public_send(getter, key, default: false) } if kase['context'].nil? && getter == :get_bool
    return -> { client.public_send(getter, key) } if kase['context'].nil?

    template = kase['context']
    -> { client.public_send(getter, key, context: template.transform_values(&:dup)) }
  end

  def allocations_per_read(read)
    200.times { read.call } # warm caches (flat keys, regexps, telemetry seen sets)
    GC.start
    GC.disable
    before = GC.stat(:total_allocated_objects)
    READS.times { read.call }
    after = GC.stat(:total_allocated_objects)
    (after - before).fdiv(READS).round(2)
  ensure
    GC.enable
  end
end
