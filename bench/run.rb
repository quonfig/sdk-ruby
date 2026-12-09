# frozen_string_literal: true

# Benchmark runner for the canonical SDK workload in integration-test-data
# bench/ (rules: integration-test-data/bench/README.md; bead qfg-hcu43.4).
#
#   bundle exec ruby bench/run.rb [--out FILE] [--quick]
#   bundle exec rake bench
#
# Writes one JSON line per scenario x case x telemetry x context_mode to
# stdout (or FILE). It is a tool a person runs, not a CI gate: wall-clock
# numbers are for trend only. --quick shortens warmup and runs for a smoke
# check; its numbers do not follow the README's measurement rules.
#
# integration-test-data is found the way the generated integration tests find
# it: a checkout named integration-test-data next to sdk-ruby.
#
# What each line measures:
# - The public typed getter only (get_bool / get_string) on a datadir client
#   loaded from bench/workspace, global context through global_context:.
# - telemetry "off": no SDK key (telemetry is gated on the key) plus the
#   standard opt-outs (context_upload_mode: :none,
#   collect_evaluation_summaries: false).
#   telemetry "default": SDK key 123-production-bench-SDK and telemetry_url
#   pointing at a local sink that answers 200; every other setting at its
#   default. Before measuring, the runner flushes the client's own reporter
#   once and fails unless the sink received a POST (see #confirm_telemetry
#   for the miss scenario).
# - context_mode "per_call": a fresh nested context hash is built inside the
#   timed loop on every operation (see #context_builder). "reused": built
#   once before the loop.
# - miss: get_bool(key, default: false), the way an application reads an
#   optional key; the default coming back is "not found".
# - allocs_per_op: GC.stat(:total_allocated_objects) delta over the measured
#   runs divided by the op count. Exact for the process; on the telemetry
#   "default" lines the reporter thread sleeps for its 60 s interval during a
#   run, so it adds nothing unless a tick lands inside the window. Ruby does
#   not count bytes exactly, so bytes_per_op is null.

require 'json'
require 'open3'
require 'optparse'
require 'time'
require 'yaml'
require 'quonfig'
require_relative '../test/support/telemetry_count_sink'

module QuonfigBench
  ITD_DIR = File.expand_path('../../integration-test-data', __dir__)
  BENCH_DIR = File.join(ITD_DIR, 'bench')
  SDK_KEY = '123-production-bench-SDK'
  MEASURED_RUNS = 5

  module_function

  def main(argv)
    opts = { out: nil, quick: false }
    OptionParser.new do |o|
      o.on('--out FILE') { |v| opts[:out] = v }
      o.on('--quick') { opts[:quick] = true }
    end.parse!(argv)

    ENV.each_key { |k| ENV.delete(k) if k.start_with?('QUONFIG_') }
    spec = load_spec
    meta = run_metadata(spec)
    sink = QuonfigTestSupport::TelemetryCountSink.start
    io = opts[:out] ? File.open(opts[:out], 'w') : $stdout
    begin
      spec['scenarios'].each do |scenario|
        %w[off default].each do |telemetry|
          client = build_client(spec, scenario, telemetry, sink)
          begin
            check_correctness(client, scenario)
            confirm_telemetry(client, sink) if telemetry == 'default'
            scenario['cases'].each do |kase|
              modes = kase['context'].nil? ? %w[none] : %w[per_call reused]
              modes.each do |mode|
                result = measure(client, scenario, kase, mode, quick: opts[:quick])
                io.puts JSON.generate(line(scenario, kase, telemetry, mode, result, meta))
                io.flush
              end
            end
          ensure
            client.stop
          end
        end
      end
    ensure
      sink.stop
      io.close if opts[:out]
    end
  end

  def load_spec
    path = File.join(BENCH_DIR, 'scenarios.yaml')
    unless File.exist?(path)
      abort "[bench] #{path} not found: clone quonfig/integration-test-data (the tag pinned in " \
            '.github/workflows/test.yaml) as a sibling of sdk-ruby.'
    end
    YAML.safe_load_file(path)
  end

  def build_client(spec, scenario, telemetry, sink)
    opts = {
      datadir: File.join(BENCH_DIR, spec.fetch('workspace')),
      environment: spec.fetch('environment'),
      enable_quonfig_user_context: false
    }
    opts[:global_context] = scenario['global_context'] if scenario['global_context']
    if telemetry == 'off'
      opts.merge!(sdk_key: nil, context_upload_mode: :none, collect_evaluation_summaries: false)
    else
      opts.merge!(sdk_key: SDK_KEY, telemetry_url: sink.url)
    end
    Quonfig::Client.new(**opts)
  end

  # A lambda that builds a fresh nested hash equal to +context+ on every
  # call, the way a hash literal in request code does: one new Hash per level,
  # holding the same frozen strings and numbers (a frozen string literal is
  # not reallocated either).
  def context_builder(context)
    template = deep_freeze(context)
    -> { fresh_hash(template) }
  end

  def fresh_hash(template)
    hash = {}
    template.each { |k, v| hash[k] = v.is_a?(Hash) ? fresh_hash(v) : v }
    hash
  end

  def deep_freeze(value)
    case value
    when Hash then value.each_value { |v| deep_freeze(v) }.freeze
    when Array then value.each { |v| deep_freeze(v) }.freeze
    when Integer, Float, true, false, nil then value
    when String then value.freeze
    else raise ArgumentError, "unsupported context value #{value.inspect}"
    end
  end

  def reader(client, scenario, kase, mode)
    key = scenario.fetch('key')
    if kase['context'].nil?
      if scenario['getter'] == 'bool'
        -> { client.get_bool(key, default: false) }
      else
        -> { client.get_string(key) }
      end
    else
      build = context_builder(kase['context'])
      getter = scenario['getter'] == 'bool' ? :get_bool : :get_string
      if mode == 'per_call'
        -> { client.public_send(getter, key, context: build.call) }
      else
        ctx = build.call
        -> { client.public_send(getter, key, context: ctx) }
      end
    end
  end

  def check_correctness(client, scenario)
    scenario['cases'].each do |kase|
      read = reader(client, scenario, kase, 'reused')
      expected = kase['expected']
      times = expected.key?('one_of') ? 200 : 1
      times.times do
        got = read.call
        ok =
          if expected.key?('one_of') then expected['one_of'].include?(got)
          elsif expected.key?('found') then got == false # the default: not found
          else got == expected['value']
          end
        raise "[bench] #{scenario['id']}/#{kase['id']}: got #{got.inspect}, expected #{expected.inspect}" unless ok
      end
    end
  end

  # Flushes the client's own reporter and waits for the sink to see a POST.
  # The miss scenario's reads (a missing key, no context) leave nothing in the
  # telemetry window, and an empty window is not posted, so for it the client
  # first reads one existing key (bench.flag.static) as a probe. The probe is
  # flushed away before anything is timed.
  def confirm_telemetry(client, sink)
    return if flushed_post?(client, sink)

    client.get_bool('bench.flag.static', default: false)
    return if flushed_post?(client, sink)

    raise '[bench] telemetry "default": the sink received no POST, so the client sent no telemetry'
  end

  def flushed_post?(client, sink)
    before = sink.posts
    client.telemetry_reporter&.flush
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    sleep 0.05 while sink.posts <= before && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
    sink.posts > before
  end

  def now_ns
    Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
  end

  # Runs +read+ in batches until +min_ns+ has elapsed (and at least +min_ops+
  # ops). Returns [ops, elapsed_ns].
  def run_for(read, min_ns, min_ops)
    ops = 0
    start = now_ns
    batch = 1_000
    loop do
      i = 0
      while i < batch
        read.call
        i += 1
      end
      ops += batch
      elapsed = now_ns - start
      return [ops, elapsed] if elapsed >= min_ns && ops >= min_ops
    end
  end

  def measure(client, scenario, kase, mode, quick:)
    read = reader(client, scenario, kase, mode)
    run_for(read, quick ? 200_000_000 : 2_000_000_000, 10_000) # warmup
    runs = quick ? 2 : MEASURED_RUNS
    min_ns = quick ? 200_000_000 : 1_000_000_000
    ns_per_op = []
    total_ops = 0
    allocs = 0
    runs.times do
      before = GC.stat(:total_allocated_objects)
      ops, elapsed = run_for(read, min_ns, 10_000)
      allocs += GC.stat(:total_allocated_objects) - before
      total_ops += ops
      ns_per_op << (elapsed.to_f / ops)
    end
    sorted = ns_per_op.sort
    median = sorted[sorted.size / 2]
    { ns_per_op: median.round(1), allocs_per_op: (allocs.to_f / total_ops).round(2) }
  end

  def line(scenario, kase, telemetry, mode, result, meta)
    {
      scenario: scenario['id'],
      case: kase['id'],
      telemetry: telemetry,
      context_mode: mode,
      ns_per_op: result[:ns_per_op],
      allocs_per_op: result[:allocs_per_op],
      bytes_per_op: nil,
      alloc_method: 'exact',
      sdk: 'sdk-ruby',
      sdk_version: meta[:sdk_version],
      runtime: meta[:runtime],
      cpu: meta[:cpu],
      date: meta[:date],
      scenarios_version: meta[:scenarios_version]
    }
  end

  def run_metadata(spec)
    {
      sdk_version: sdk_version,
      runtime: "ruby #{RUBY_VERSION}#{' +YJIT' if yjit_enabled?}",
      cpu: cpu_name,
      date: Time.now.utc.iso8601,
      scenarios_version: spec.fetch('version')
    }
  end

  def yjit_enabled?
    defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enabled?) && RubyVM::YJIT.enabled?
  end

  # The released version when HEAD is that release's tag, otherwise
  # <version>+<short sha>.
  def sdk_version
    root = File.expand_path('..', __dir__)
    sha = git_output(root, 'rev-parse', '--short', 'HEAD')
    tag = git_output(root, 'describe', '--tags', '--exact-match', 'HEAD')
    return Quonfig::VERSION if sha.empty? || tag == "v#{Quonfig::VERSION}"

    "#{Quonfig::VERSION}+#{sha}"
  end

  def git_output(root, *args)
    out, status = Open3.capture2('git', '-C', root, *args, err: File::NULL)
    status.success? ? out.strip : ''
  rescue SystemCallError
    ''
  end

  def cpu_name
    arch = RbConfig::CONFIG['host_cpu']
    model =
      if RUBY_PLATFORM.include?('darwin')
        out, status = Open3.capture2('sysctl', '-n', 'machdep.cpu.brand_string', err: File::NULL)
        status.success? ? out.strip : ''
      elsif File.exist?('/proc/cpuinfo')
        File.read('/proc/cpuinfo')[/^model name\s*:\s*(.+)$/, 1].to_s.strip
      end
    model = 'unknown' if model.nil? || model.empty?
    "#{model} #{arch}"
  end
end

QuonfigBench.main(ARGV) if $PROGRAM_NAME == __FILE__
