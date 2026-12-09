# frozen_string_literal: true

require 'digest'
require 'json'
require 'zlib'
require 'quonfig'
require_relative '../support/telemetry_count_sink'

# Replay of the shared golden evaluation corpus
# (integration-test-data/corpus/golden-v1, README there) through the PUBLIC
# Quonfig::Client, producing this SDK's canonical output stream.
#
# - One datadir client per distinct global context, telemetry at default
#   settings (an SDK key plus telemetry_url pointing at a local sink; the
#   SDK's own reporter runs).
# - Context tiers are passed separately: global -> global_context:,
#   block -> client.with_context(block), local -> the per-call context
#   (BoundClient#in_context(local) when there is a block). The SDK merges.
# - Typed getters raise under on_no_default: :raise (the default); the error
#   class comes from the public exception, mapped as
#   integration-test-data/generators/src/shared/error-mapping.ts does.
module GoldenCorpus
  # Same sibling layout the generated integration tests use
  # (test/integration/test_helpers.rb: ../../../integration-test-data).
  ITD_DIR = File.expand_path('../../../integration-test-data', __dir__)
  CORPUS_DIR = File.join(ITD_DIR, 'corpus', 'golden-v1')
  SDK_KEY = '123-production-golden-SDK'

  ERROR_CLASSES = {
    Quonfig::Errors::MissingDefaultError => 'missing_default',
    Quonfig::Errors::TypeMismatchError => 'type_mismatch',
    Quonfig::Errors::EnvVarParseError => 'unable_to_coerce_env_var',
    Quonfig::Errors::MissingEnvVarError => 'missing_env_var',
    Quonfig::Errors::DecryptionError => 'unable_to_decrypt'
  }.freeze

  GETTERS = {
    'STRING' => :get_string,
    'INT' => :get_int,
    'BOOLEAN' => :get_bool,
    'DOUBLE' => :get_float,
    'STRING_LIST' => :get_string_list,
    'DURATION' => :get_duration,
    'JSON' => :get_json
  }.freeze

  MAX_SAFE = 2**53

  Result = Struct.new(:lines, :diffs, :reads, :cases, :posts, keyword_init: true)

  module_function

  def corpus_dir
    unless File.exist?(File.join(CORPUS_DIR, 'cases.jsonl.gz'))
      raise "[golden corpus] not found at #{CORPUS_DIR}: clone quonfig/integration-test-data " \
            '(the tag pinned in .github/workflows/test.yaml) as a sibling of sdk-ruby.'
    end

    CORPUS_DIR
  end

  # Runs every case. Returns the canonical stream lines (one per case) and the
  # reads whose output differs from the corpus's expected output.
  def replay
    dir = corpus_dir
    lines = []
    diffs = []
    reads_n = 0
    header = nil
    sink = QuonfigTestSupport::TelemetryCountSink.start
    clients = {}
    saved_env = ENV.to_h
    begin
      Zlib::GzipReader.open(File.join(dir, 'cases.jsonl.gz')) do |gz|
        gz.each_line do |raw|
          if header.nil?
            header = JSON.parse(raw)
            prepare_env(header)
            next
          end
          kase = JSON.parse(raw)
          outputs = run_case(kase, header, dir, sink, clients)
          stream = [kase['id']]
          kase['reads'].each_with_index do |rd, i|
            reads_n += 1
            label = rd['function'] == 'enabled' ? 'enabled' : "get #{rd['type']}"
            out = outputs[i]
            if rd.key?('expected_one_of')
              member = rd['expected_one_of'].any? { |e| same?(e, out) }
              stream << (member ? 'one_of' : out)
              diffs << diff(kase['id'], label, out, rd['expected_one_of'], one_of: true) unless member
            else
              stream << out
              diffs << diff(kase['id'], label, out, rd['expected']) unless same?(rd['expected'], out)
            end
          end
          lines << stream.join("\t")
        end
      end
    ensure
      clients.each_value(&:stop) # flushes the live telemetry window
      posts = sink.posts
      sink.stop
      ENV.replace(saved_env)
    end
    Result.new(lines: lines, diffs: diffs, reads: reads_n, cases: lines.size, posts: posts)
  end

  def stream_text(lines)
    lines.map { |l| "#{l}\n" }.join
  end

  def sha256(lines)
    Digest::SHA256.hexdigest(stream_text(lines))
  end

  def prepare_env(header)
    # No ambient QUONFIG_* setting (SDK key, dir, environment, dev context,
    # keysets) may leak into the replay.
    ENV.each_key { |k| ENV.delete(k) if k.start_with?('QUONFIG_') }
    header.fetch('env_vars', {}).each { |k, v| ENV[k] = v }
    header.fetch('unset_env_vars', []).each { |k| ENV.delete(k) }
  end

  def client_for(contexts, header, dir, sink, clients)
    has_global = contexts.key?('global')
    global = contexts['global']
    cache_key = has_global ? JSON.generate(global) : nil
    clients[cache_key] ||= begin
      opts = {
        datadir: File.join(dir, header.fetch('workspace')),
        environment: header.fetch('environment'),
        sdk_key: SDK_KEY,
        telemetry_url: sink.url,
        enable_quonfig_user_context: false,
        on_no_default: :raise
      }
      opts[:global_context] = global if has_global
      Quonfig::Client.new(**opts)
    end
  end

  def run_case(kase, header, dir, sink, clients)
    contexts = kase['contexts'] || {}
    client = client_for(contexts, header, dir, sink, clients)
    key = kase['key']
    has_block = contexts.key?('block')
    has_local = contexts.key?('local')
    if has_block
      scope = client.with_context(contexts['block'])
      scope = scope.in_context(contexts['local']) if has_local
    end

    kase['reads'].map do |rd|
      if rd['function'] == 'enabled'
        value =
          if has_block then scope.enabled?(key)
          elsif has_local then client.enabled?(key, contexts['local'])
          else client.enabled?(key)
          end
        "{\"value\":#{canonical_json(value)}}"
      else
        typed_read(rd['type'], key, client, scope, has_block, has_local, contexts['local'])
      end
    end
  end

  def typed_read(type, key, client, scope, has_block, has_local, local)
    getter = GETTERS.fetch(type)
    value =
      if has_block then scope.public_send(getter, key)
      elsif has_local then client.public_send(getter, key, context: local)
      else client.public_send(getter, key)
      end
    "{\"found\":true,\"value\":#{canonical_value(type, value)}}"
  rescue StandardError => e
    cls = ERROR_CLASSES.find { |klass, _| e.is_a?(klass) }&.last || "exception:#{e.class}"
    "{\"found\":false,\"error\":#{JSON.generate(cls)}}"
  end

  def canonical_value(type, value)
    return canonical_double(value) if type == 'DOUBLE' && value.is_a?(Float)

    canonical_json(value)
  end

  # Canonical JSON (corpus README, "JSON values"): sorted keys, no
  # whitespace, whole numbers within +/-2^53 as integers, other numbers as
  # canonical doubles.
  def canonical_json(value)
    case value
    when Hash
      "{#{value.keys.map(&:to_s).sort.map { |k| "#{JSON.generate(k)}:#{canonical_json(fetch_key(value, k))}" }.join(',')}}"
    when Array then "[#{value.map { |v| canonical_json(v) }.join(',')}]"
    when Integer then value.to_s
    when Float
      if value.finite? && value == value.round && value.abs <= MAX_SAFE
        value.to_i.to_s
      else
        canonical_double(value)
      end
    when String then JSON.generate(value)
    when Symbol then JSON.generate(value.to_s)
    when true, false then value.to_s
    when nil then 'null'
    else JSON.generate(value.to_s)
    end
  end

  def fetch_key(hash, key)
    hash.key?(key) ? hash[key] : hash[key.to_sym]
  end

  # Shortest round-trip digits laid out as ECMAScript Number#toString, with
  # ".0" appended when that form has neither "." nor "e".
  def canonical_double(float)
    raise ArgumentError, "non-finite double #{float}" unless float.finite?
    return '0.0' if float.zero?

    sign = float.negative? ? '-' : ''
    digits, n = decimal_digits(float.abs)
    k = digits.length
    s =
      if n.between?(k, 21)
        digits + ('0' * (n - k))
      elsif n.positive? && n <= 21
        "#{digits[0, n]}.#{digits[n..]}"
      elsif n > -6 && n <= 0
        "0.#{'0' * -n}#{digits}"
      else
        e = n - 1
        exp = "e#{e.negative? ? '-' : '+'}#{e.abs}"
        k == 1 ? "#{digits}#{exp}" : "#{digits[0]}.#{digits[1..]}#{exp}"
      end
    s += '.0' unless s.include?('.') || s.include?('e')
    sign + s
  end

  # [digits, n] with value = 0.digits x 10^n, digits without leading or
  # trailing zeros. Ruby's Float#to_s already gives the shortest round-trip
  # digits; only the layout differs.
  def decimal_digits(float)
    text = float.to_s
    mantissa, exp = text.split('e')
    exp = exp.to_i
    int_part, frac_part = mantissa.split('.')
    frac_part ||= ''
    all = int_part + frac_part
    point = int_part.length + exp
    lead = all[/\A0*/].length
    all = all[lead..]
    point -= lead
    all = all.sub(/0+\z/, '')
    [all, point]
  end

  def same?(expected, actual_text)
    expected == JSON.parse(actual_text)
  end

  def diff(id, label, actual_text, expected, one_of: false)
    actual = JSON.parse(actual_text)
    exp_classes = one_of ? expected.map { |e| outcome_class(e) }.uniq.sort.join('|') : outcome_class(expected)
    shape = "#{label}: sdk-ruby #{outcome_class(actual)} / expected #{'one_of ' if one_of}#{exp_classes}"
    expected_text = one_of ? "one_of #{expected.map { |e| canonical_json(e) }.join(' | ')}" : canonical_json(expected)
    { id: id, read: label, shape: shape, actual: actual_text, expected: expected_text }
  end

  def outcome_class(out)
    return "value #{out['value']}" if out.key?('value') && !out.key?('found')
    return 'found' if out['found']

    out['error'].to_s
  end

  # Report of differences from the reference, grouped by shape. Never raises.
  def report_text(result)
    out = "sdk-ruby vs golden-v1 reference: #{result.diffs.size} differing reads " \
          "out of #{result.reads} (#{result.cases} cases)\n"
    result.diffs.group_by { |d| d[:shape] }.sort_by { |shape, ds| [-ds.size, shape] }.each do |shape, ds|
      out << "\n## #{shape}: #{ds.size} reads\n"
      ds.first(3).each do |d|
        out << "  example #{d[:id]} #{d[:read]}: sdk-ruby #{d[:actual]} expected #{d[:expected]}\n"
      end
      out << "  ids: #{ds.map { |d| d[:id] }.uniq.join(' ')}\n"
    end
    out
  end
end
