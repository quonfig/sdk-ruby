# frozen_string_literal: true

require 'date'

module Quonfig
  # Evaluates configs pulled from a ConfigStore against a Context.
  #
  # Public API shape mirrors sdk-node's Evaluator (src/evaluator.ts):
  #   evaluator = Quonfig::Evaluator.new(store)
  #   result    = evaluator.evaluate_config(cfg, context, resolver: resolver)
  #
  # Since qfg-dk6.10 this class owns the full operator matrix against the JSON
  # Criterion shape (propertyName / operator / valueToMatch). It accepts
  # configs in either of two shapes:
  #
  # - The ConfigResponse hash produced by Quonfig::Datadir.to_config_response
  #   and IntegrationTestHelpers.to_config_response — symbol or string keys at
  #   the top level (id, key, type, value_type/valueType, default, environment)
  #   with JSON rules/criteria inside as plain hashes with string keys.
  # The legacy protobuf-shaped Config object is no longer supported.
  #
  # evaluate_config returns an EvalResult that exposes the matched value via
  # #unwrapped_value (coerced into a native Ruby type per value.type) and
  # #value (the raw JSON Value hash). If nothing matches it returns nil, which
  # Resolver#get relays to callers.
  class Evaluator
    # Operator constants — kept as strings for direct comparison with the wire
    # format (no symbol conversion on the hot path).
    OP_NOT_SET                         = 'NOT_SET'
    OP_ALWAYS_TRUE                     = 'ALWAYS_TRUE'
    OP_PROP_IS_ONE_OF                  = 'PROP_IS_ONE_OF'
    OP_PROP_IS_NOT_ONE_OF              = 'PROP_IS_NOT_ONE_OF'
    OP_PROP_STARTS_WITH_ONE_OF         = 'PROP_STARTS_WITH_ONE_OF'
    OP_PROP_DOES_NOT_START_WITH_ONE_OF = 'PROP_DOES_NOT_START_WITH_ONE_OF'
    OP_PROP_ENDS_WITH_ONE_OF           = 'PROP_ENDS_WITH_ONE_OF'
    OP_PROP_DOES_NOT_END_WITH_ONE_OF   = 'PROP_DOES_NOT_END_WITH_ONE_OF'
    OP_PROP_CONTAINS_ONE_OF            = 'PROP_CONTAINS_ONE_OF'
    OP_PROP_DOES_NOT_CONTAIN_ONE_OF    = 'PROP_DOES_NOT_CONTAIN_ONE_OF'
    OP_PROP_MATCHES                    = 'PROP_MATCHES'
    OP_PROP_DOES_NOT_MATCH             = 'PROP_DOES_NOT_MATCH'
    OP_HIERARCHICAL_MATCH              = 'HIERARCHICAL_MATCH'
    OP_IN_INT_RANGE                    = 'IN_INT_RANGE'
    OP_PROP_GREATER_THAN               = 'PROP_GREATER_THAN'
    OP_PROP_GREATER_THAN_OR_EQUAL      = 'PROP_GREATER_THAN_OR_EQUAL'
    OP_PROP_LESS_THAN                  = 'PROP_LESS_THAN'
    OP_PROP_LESS_THAN_OR_EQUAL         = 'PROP_LESS_THAN_OR_EQUAL'
    OP_PROP_BEFORE                     = 'PROP_BEFORE'
    OP_PROP_AFTER                      = 'PROP_AFTER'
    OP_PROP_SEMVER_LESS_THAN           = 'PROP_SEMVER_LESS_THAN'
    OP_PROP_SEMVER_EQUAL               = 'PROP_SEMVER_EQUAL'
    OP_PROP_SEMVER_GREATER_THAN        = 'PROP_SEMVER_GREATER_THAN'
    OP_IN_SEG                          = 'IN_SEG'
    OP_NOT_IN_SEG                      = 'NOT_IN_SEG'
    OP_IS_PRESENT                      = 'IS_PRESENT'
    OP_IS_NOT_PRESENT                  = 'IS_NOT_PRESENT'

    MAX_SAFE_INTEGER = (2**53) - 1

    EMPTY_SEG_PATH = [].freeze
    private_constant :EMPTY_SEG_PATH

    # resolve_segment answers ([found, in_segment]); shared, never mutated.
    SEGMENT_MISSING = [false, false].freeze
    SEGMENT_IN = [true, true].freeze
    SEGMENT_OUT = [true, false].freeze
    private_constant :SEGMENT_MISSING, :SEGMENT_IN, :SEGMENT_OUT

    # Timestamp grammar for PROP_BEFORE / PROP_AFTER; see #date_to_millis.
    INTEGER_STRING = /\A-?[0-9]+\z/
    RFC3339_TIMESTAMP = /
      \A(?<y>[0-9]{4})-(?<mo>[0-9]{2})-(?<d>[0-9]{2})
      T(?<h>[0-9]{2}):(?<mi>[0-9]{2}):(?<s>[0-9]{2})(?:\.(?<frac>[0-9]+))?
      (?:Z|(?<sign>[+-])(?<oh>[0-9]{2}):(?<om>[0-9]{2}))\z
    /x

    MAGIC_CURRENT_TIME_PROPS = %w[quonfig.current-time prefab.current-time reforge.current-time].freeze

    # PROP_MATCHES / PROP_DOES_NOT_MATCH match timeout (qfg-goi1.2.11). Ruby
    # 3.2+ supports Regexp.new(src, timeout:); Regexp::TimeoutError is a
    # RegexpError, so a pattern that runs away (backreferences and lookarounds
    # defeat Onigmo's memoization) does not match instead of pinning a
    # thread. Ruby 3.0/3.1 have no timeout and are unchanged.
    REGEX_MATCH_TIMEOUT_SECONDS = 0.1
    REGEX_TIMEOUT_SUPPORTED = Regexp.respond_to?(:timeout)

    attr_reader :store
    attr_accessor :project_env_id, :env_id

    # Compiled PROP_MATCHES patterns kept per evaluator. Patterns come from
    # configs, so the set is small; past the cap a pattern is compiled per
    # evaluation as before.
    REGEXP_CACHE_MAX = 1_000

    def initialize(store, project_env_id: 0, env_id: nil, namespace: nil, base_client: nil)
      @store = store
      @regexp_cache = Concurrent::Map.new
      @project_env_id = project_env_id
      @env_id = env_id
      @namespace = namespace
      @base_client = base_client
    end

    # Evaluate +config+ against +context+ and return an EvalResult (or nil if
    # no rule matched). +context+ may be a Quonfig::Context or a plain Hash.
    def evaluate_config(config, context, resolver: nil)
      ctx = coerce_context(context)
      env = config_environment(config)

      if env && @env_id && env_id_of(env) == @env_id
        match = evaluate_rules(env_rules(env), ctx, config)
        return match if match
      end

      default_rules = default_rules_of(config)
      match = evaluate_rules(default_rules, ctx, config)
      return match if match

      nil
    end

    private

    # --- Shape coercion helpers -----------------------------------------

    def coerce_context(context)
      return context if context.is_a?(Quonfig::Context)
      return Quonfig::Context.new({}) if context.nil?

      Quonfig::Context.new(context)
    end

    # +hash+[+sym+] if present, else +hash+[+str+], else nil. Configs from
    # JSON have String keys and test helpers may use Symbols; both spellings
    # are passed in (a Symbol and a frozen String literal) so a lookup
    # allocates nothing. Symbol first, as before.
    def hget(hash, sym, str)
      return nil if hash.nil?
      return hash[sym] if hash.key?(sym)
      return hash[str] if hash.key?(str)

      nil
    end

    def default_rules_of(config)
      default = hget(config, :default, 'default')
      rules = hget(default, :rules, 'rules') || []
      Array(rules)
    end

    def config_environment(config)
      hget(config, :environment, 'environment')
    end

    def env_id_of(env)
      hget(env, :id, 'id')
    end

    def env_rules(env)
      Array(hget(env, :rules, 'rules') || [])
    end

    # --- Rule evaluation ------------------------------------------------

    # +seg_path+ holds the keys of the configs being evaluated above this one
    # through IN_SEG / NOT_IN_SEG, so segment resolution can detect a
    # reference cycle instead of recursing until SystemStackError
    # (qfg-9dxb.7). It is a path, not a global visited set, so a diamond (two
    # segments that both reference a third) still resolves.
    def evaluate_rules(rules, context, config, seg_path = EMPTY_SEG_PATH)
      rules.each_with_index do |rule, index|
        criteria = Array(hget(rule, :criteria, 'criteria') || [])
        next unless all_criteria_match?(criteria, context, config, seg_path)

        value_hash = hget(rule, :value, 'value')
        return EvalResult.matched(value_hash, index, config)
      end
      nil
    end

    def all_criteria_match?(criteria, context, config, seg_path)
      criteria.all? { |c| evaluate_criterion(c, context, config, seg_path) }
    end

    # --- Per-operator evaluation ---------------------------------------
    #
    # Faithful port of sdk-node/src/operators.ts evaluateCriterion. Matches
    # context-exists / missing-context semantics (e.g. PROP_IS_NOT_ONE_OF is
    # true when context is missing).
    def evaluate_criterion(criterion, context, config, seg_path)
      property_name = hget(criterion, :propertyName, 'propertyName') || ''
      operator = hget(criterion, :operator, 'operator')
      match_value = hget(criterion, :valueToMatch, 'valueToMatch')

      context_value = lookup_context_value(context, property_name)
      context_exists = !context_value.nil?

      case operator
      when OP_NOT_SET, nil
        false

      when OP_ALWAYS_TRUE
        true

      when OP_PROP_IS_ONE_OF, OP_PROP_IS_NOT_ONE_OF
        if context_exists && match_value
          match_list = raw_string_list(match_value)
          if match_list
            match_found =
              if context_value.is_a?(Array)
                context_value.any? { |cv| string_list_include?(match_list, to_s_nil(cv)) }
              else
                string_list_include?(match_list, to_s_nil(context_value))
              end
            return match_found == (operator == OP_PROP_IS_ONE_OF)
          end
        end
        operator == OP_PROP_IS_NOT_ONE_OF

      when OP_PROP_STARTS_WITH_ONE_OF, OP_PROP_DOES_NOT_START_WITH_ONE_OF
        if context_exists && match_value
          match_list = raw_string_list(match_value)
          if match_list
            cv = to_s_nil(context_value)
            match_found = match_list.any? { |p| cv.start_with?(to_s_nil(p)) }
            return match_found == (operator == OP_PROP_STARTS_WITH_ONE_OF)
          end
        end
        operator == OP_PROP_DOES_NOT_START_WITH_ONE_OF

      when OP_PROP_ENDS_WITH_ONE_OF, OP_PROP_DOES_NOT_END_WITH_ONE_OF
        if context_exists && match_value
          match_list = raw_string_list(match_value)
          if match_list
            cv = to_s_nil(context_value)
            match_found = match_list.any? { |p| cv.end_with?(to_s_nil(p)) }
            return match_found == (operator == OP_PROP_ENDS_WITH_ONE_OF)
          end
        end
        operator == OP_PROP_DOES_NOT_END_WITH_ONE_OF

      when OP_PROP_CONTAINS_ONE_OF, OP_PROP_DOES_NOT_CONTAIN_ONE_OF
        if context_exists && match_value
          match_list = raw_string_list(match_value)
          if match_list
            cv = to_s_nil(context_value)
            match_found = match_list.any? { |p| cv.include?(to_s_nil(p)) }
            return match_found == (operator == OP_PROP_CONTAINS_ONE_OF)
          end
        end
        operator == OP_PROP_DOES_NOT_CONTAIN_ONE_OF

      when OP_PROP_MATCHES, OP_PROP_DOES_NOT_MATCH
        mv = hget(match_value, :value, 'value')
        if context_exists && context_value.is_a?(String) && mv.is_a?(String)
          begin
            re = compiled_regexp(mv)
            matched = re.match?(context_value)
            return matched == (operator == OP_PROP_MATCHES)
          rescue RegexpError
            return false
          end
        end
        false

      when OP_HIERARCHICAL_MATCH
        if context_exists && match_value
          cv = to_s_nil(context_value)
          mv = to_s_nil(hget(match_value, :value, 'value'))
          return cv.start_with?(mv)
        end
        false

      when OP_IN_INT_RANGE
        if context_exists && match_value
          start_v, end_v = extract_int_range(match_value)
          num_val = to_float(context_value)
          return num_val >= start_v && num_val < end_v unless num_val.nil?
        end
        false

      when OP_PROP_GREATER_THAN, OP_PROP_GREATER_THAN_OR_EQUAL,
           OP_PROP_LESS_THAN, OP_PROP_LESS_THAN_OR_EQUAL
        if context_exists && match_value && context_value.is_a?(Numeric)
          mv = hget(match_value, :value, 'value')
          return false unless numeric_value?(mv)

          cmp = compare_numbers(context_value, mv)
          return false if cmp.nil?

          case operator
          when OP_PROP_GREATER_THAN          then return cmp.positive?
          when OP_PROP_GREATER_THAN_OR_EQUAL then return cmp >= 0
          when OP_PROP_LESS_THAN             then return cmp.negative?
          when OP_PROP_LESS_THAN_OR_EQUAL    then return cmp <= 0
          end
        end
        false

      when OP_PROP_BEFORE, OP_PROP_AFTER
        if context_exists && match_value
          context_millis = date_to_millis(context_value)
          match_millis = date_to_millis(hget(match_value, :value, 'value'))
          if context_millis && match_millis
            return operator == OP_PROP_BEFORE ? context_millis < match_millis : context_millis > match_millis
          end
        end
        false

      when OP_PROP_SEMVER_LESS_THAN, OP_PROP_SEMVER_EQUAL, OP_PROP_SEMVER_GREATER_THAN
        mv = hget(match_value, :value, 'value')
        if context_exists && context_value.is_a?(String) && mv.is_a?(String)
          sv_ctx = SemanticVersion.parse_quietly(context_value, allow_abbreviated: true)
          sv_mv  = SemanticVersion.parse_quietly(mv, allow_abbreviated: true)
          if sv_ctx && sv_mv
            cmp = (sv_ctx <=> sv_mv)
            case operator
            when OP_PROP_SEMVER_LESS_THAN    then return cmp.negative?
            when OP_PROP_SEMVER_EQUAL        then return cmp.zero?
            when OP_PROP_SEMVER_GREATER_THAN then return cmp.positive?
            end
          end
        end
        false

      when OP_IS_PRESENT, OP_IS_NOT_PRESENT
        # Presence is type-agnostic: empty string "", 0, and false are all
        # PRESENT. Only nil / missing key (incl. nested) is NOT present.
        # `lookup_context_value` already gives context_exists=true iff the
        # resolved value is non-nil — exactly the semantic we need. Do not
        # use ActiveSupport's #present? / #blank? here: they treat "" and
        # false as blank, which is the wrong behaviour for this operator.
        return context_exists if operator == OP_IS_PRESENT

        !context_exists

      when OP_IN_SEG, OP_NOT_IN_SEG
        if match_value
          segment_key = to_s_nil(hget(match_value, :value, 'value'))
          found, result = resolve_segment(segment_key, context, config, seg_path)
          return operator == OP_NOT_IN_SEG unless found

          return result == (operator == OP_IN_SEG)
        end
        operator == OP_NOT_IN_SEG

      else
        false
      end
    end

    # The context value for +property_name+ (nil when absent). The property
    # exists exactly when this is non-nil.
    def lookup_context_value(context, property_name)
      return (Time.now.utc.to_f * 1000).to_i if MAGIC_CURRENT_TIME_PROPS.include?(property_name)
      return nil if property_name.nil? || property_name.empty?

      context.get(property_name)
    end

    # The Regexp for pattern +src+, compiled once. Raises RegexpError for an
    # invalid pattern (never cached), which the caller turns into "no match".
    def compiled_regexp(src)
      cached = @regexp_cache[src]
      return cached if cached

      re = REGEX_TIMEOUT_SUPPORTED ? Regexp.new(src, timeout: REGEX_MATCH_TIMEOUT_SECONDS) : Regexp.new(src)
      @regexp_cache[src] = re if @regexp_cache.size < REGEXP_CACHE_MAX
      re
    end

    # --- Segment resolution -------------------------------------------

    def resolve_segment(segment_key, context, config, seg_path)
      return SEGMENT_MISSING if segment_key.nil? || segment_key.empty?

      # A reference back onto the current evaluation path is a cycle. Treat
      # it like a missing segment (IN_SEG false, NOT_IN_SEG true), matching
      # sdk-go (qfg-9dxb.4).
      current_key = hget(config, :key, 'key').to_s
      return SEGMENT_MISSING if segment_key == current_key || seg_path.include?(segment_key)

      seg_config = @store.get(segment_key)
      return SEGMENT_MISSING if seg_config.nil?

      # Segments have no environment-specific rules in the JSON shape; we
      # evaluate against default rules only (mirrors sdk-node behaviour —
      # evaluate_config with env_id='' falls through to default).
      match = evaluate_rules(default_rules_of(seg_config), context, seg_config, seg_path.dup.push(current_key))
      return SEGMENT_MISSING if match.nil?

      match.raw_value ? SEGMENT_IN : SEGMENT_OUT
    end

    # --- Type coercion helpers ----------------------------------------

    # Canonical string form (qfg-goi1.5 R1) for *_ONE_OF, the string
    # operators and HIERARCHICAL_MATCH: strings as-is, booleans as
    # "true"/"false", and an integral number below 2^53 as plain digits
    # whatever its runtime type, so 1.0 is "1" and 5e9 is "5000000000"
    # (Float#to_s would give "1.0" and "5.0e9").
    def to_s_nil(v)
      return '' if v.nil?
      return v if v.is_a?(String)
      return canonical_number(v) if v.is_a?(Numeric) && !v.is_a?(Integer)

      v.to_s
    end

    def canonical_number(v)
      return v.to_s unless v.real?
      return v.to_s if v.respond_to?(:finite?) && !v.finite?
      return v.to_s unless v == v.truncate && v.abs <= MAX_SAFE_INTEGER

      v.to_i.to_s
    end

    # The stored match list of a string_list Value, uncopied (nil unless it
    # is an Array). Callers compare each element through #to_s_nil, so no
    # converted list is built per evaluation.
    def raw_string_list(value_hash)
      return nil if value_hash.nil?

      raw = hget(value_hash, :value, 'value')
      raw.is_a?(Array) ? raw : nil
    end

    # True if any element of +raw_list+, in canonical string form, == +str+.
    def string_list_include?(raw_list, str)
      raw_list.any? { |m| to_s_nil(m) == str }
    end

    def numeric_value?(v)
      return true if v.is_a?(Numeric)
      return false unless v.is_a?(String)

      stripped = v.strip
      return false if stripped.empty?

      !Float(stripped, exception: false).nil?
    end

    def to_float(v)
      return v.to_f if v.is_a?(Numeric)
      return nil unless v.is_a?(String)

      Float(v, exception: false)
    end

    def compare_numbers(a, b)
      af = to_float(a)
      bf = to_float(b)
      return nil if af.nil? || bf.nil?

      af <=> bf
    end

    def extract_int_range(value_hash)
      min = -(2**53) + 1 # approx Number.MIN_SAFE_INTEGER
      max = (2**53) - 1
      raw = hget(value_hash, :value, 'value')
      return [min, max] unless raw.is_a?(Hash)

      start_v = to_float(hget(raw, :start, 'start'))
      end_v = to_float(hget(raw, :end, 'end'))
      [start_v || min, end_v || max]
    end

    # The ONE timestamp grammar for PROP_BEFORE / PROP_AFTER (qfg-goi1.5 R5),
    # applied to both the context value and the criterion: a number (epoch
    # ms, truncated), an all-digit string (epoch ms), or RFC3339 with an
    # uppercase T and a Z or numeric offset (fractional seconds allowed,
    # truncated to ms). Date-only, offset-less and free-form strings are not
    # timestamps and never match. This replaces DateTime.parse, which read
    # any of those (offset-less as UTC).
    def date_to_millis(val)
      case val
      when Integer
        val
      when Float
        val.finite? ? val.to_i : nil
      when String
        return Integer(val, 10) if INTEGER_STRING.match?(val)

        rfc3339_to_millis(val)
      end
    end

    def rfc3339_to_millis(str)
      m = RFC3339_TIMESTAMP.match(str)
      return nil if m.nil?

      y, mo, d, h, mi, s = %i[y mo d h mi s].map { |k| m[k].to_i }
      return nil unless Date.valid_date?(y, mo, d) && h <= 23 && mi <= 59 && s <= 59

      offset_seconds = 0
      if m[:sign]
        oh = m[:oh].to_i
        om = m[:om].to_i
        return nil if oh > 23 || om > 59

        offset_seconds = ((oh * 3600) + (om * 60)) * (m[:sign] == '-' ? -1 : 1)
      end
      epoch_seconds = Time.utc(y, mo, d, h, mi, s).to_i - offset_seconds
      (epoch_seconds * 1000) + (m[:frac] || '').ljust(3, '0')[0, 3].to_i
    end
  end

  # Result of a matched config evaluation. Provides the caller with both the
  # raw JSON Value hash (#value) and a coerced Ruby value (#unwrapped_value).
  # The test suite and integration helpers consume both shapes.
  class EvalResult
    # Integer reason codes for the api-telemetry EvalSummaries wire
    # format. Match sdk-node/src/reason.ts.
    REASON_UNKNOWN          = 0
    REASON_STATIC           = 1
    REASON_TARGETING_MATCH  = 2
    REASON_SPLIT            = 3

    attr_reader :value, :rule_index, :config, :reportable_value, :hash_property_missing
    attr_accessor :weighted_value_index

    def initialize(value:, rule_index:, config:, weighted_value_index: nil, reportable_value: nil,
                   hash_property_missing: false)
      init_fields(value, rule_index, config, weighted_value_index, reportable_value, hash_property_missing)
    end

    # Same as new(value:, rule_index:, config:, ...), built without the
    # keyword Hash that Class#new allocates for #initialize's keywords. Read
    # path only.
    def self.matched(value, rule_index, config, reportable_value = nil, weighted_value_index = nil,
                     hash_property_missing = nil)
      result = allocate
      result.send(:init_fields, value, rule_index, config, weighted_value_index, reportable_value,
                  hash_property_missing || false)
      result
    end

    private

    def init_fields(value, rule_index, config, weighted_value_index, reportable_value, hash_property_missing)
      @value = value
      @rule_index = rule_index
      @config = config
      @weighted_value_index = weighted_value_index
      # True when a weighted rollout's hash property was missing from the
      # context and an empty value was hashed instead (qfg-9dxb.8).
      @hash_property_missing = hash_property_missing
      # Telemetry-safe substitute for #unwrapped_value. Set by Resolver when
      # the underlying Value was confidential / decryptWith, so callers
      # (the eval-summary aggregator) never see the plaintext. Mirrors
      # ReforgeHQ/sdk-ruby ConfigValueUnwrapper#reportable_value (the
      # `*****<5-md5>` hash form).
      @reportable_value = reportable_value
    end

    public

    # Integer reason code for telemetry. Mirrors sdk-node's computeReason:
    # SPLIT when a weighted variant is picked, STATIC when the first rule
    # of a config with no targeting rules matched, otherwise TARGETING_MATCH.
    def wire_reason
      return REASON_SPLIT unless @weighted_value_index.nil?
      return REASON_STATIC if @rule_index.zero? && !EvalResult.send(:targeting_rules?, @config)

      REASON_TARGETING_MATCH
    end

    # OpenFeature-aligned reason string. Same classification logic as
    # +wire_reason+ but as a public string the OF provider (and any
    # third-party consumer of EvaluationDetails) can pass straight through.
    #
    # Returns one of: "STATIC", "TARGETING_MATCH", "SPLIT".
    def of_reason
      case wire_reason
      when REASON_STATIC          then EvaluationDetails::REASON_STATIC
      when REASON_SPLIT           then EvaluationDetails::REASON_SPLIT
      else                             EvaluationDetails::REASON_TARGETING_MATCH
      end
    end

    # True if any rule on the config (default or environment) has a
    # non-ALWAYS_TRUE criterion. Used to decide STATIC vs TARGETING_MATCH.
    def self.targeting_rules?(config)
      return false if config.nil?

      section_targets?(config['default'] || config[:default]) ||
        section_targets?(config['environment'] || config[:environment])
    end
    private_class_method :targeting_rules?

    def self.section_targets?(section)
      return false if section.nil?

      rules = section['rules'] || section[:rules]
      return false if rules.nil?

      rules.any? do |rule|
        criteria = rule['criteria'] || rule[:criteria]
        !criteria.nil? && criteria.any? { |c| (c['operator'] || c[:operator]) != 'ALWAYS_TRUE' }
      end
    end
    private_class_method :section_targets?

    # Raw underlying value without type coercion.
    def raw_value
      return nil if @value.nil?

      @value[:value] || @value['value']
    end

    # The declared Value type ('string', 'int', 'bool', ...). Nil if unset.
    def type
      return nil if @value.nil?

      @value[:type] || @value['type']
    end

    # Ruby-native value after type coercion. Mirrors sdk-node Resolver#unwrapValue.
    def unwrapped_value
      raw = raw_value
      case type
      when 'bool' then !!raw
      when 'int'
        return raw if raw.is_a?(Integer)
        return raw.to_i if raw.is_a?(Numeric)

        Integer(raw.to_s, 10)
      when 'double'
        return raw.to_f if raw.is_a?(Numeric)

        Float(raw.to_s)
      when 'string'      then raw.to_s
      when 'string_list' then raw.is_a?(Array) ? raw.map(&:to_s) : []
      when 'log_level'   then raw.is_a?(Numeric) ? raw : raw.to_s
      when 'duration'    then duration_to_millis(raw)
      when 'json'
        # JSON values must be native JS/Ruby types on the wire. Hashes and
        # Arrays are copied so a caller mutating the result cannot rewrite
        # the cached config for every later read (qfg-goi1.10.3, sdk-go
        # qfg-9dxb.6). Leaf values (strings included) are not copied.
        copy_json_containers(raw)
      else
        raw
      end
    end

    # Convenience for callers that don't care about coercion — mirrors
    # the {type, value} shape sdk-node emits.
    def value_type
      type
    end

    private

    def copy_json_containers(value)
      case value
      when Hash then value.to_h { |k, v| [k, copy_json_containers(v)] }
      when Array then value.map { |v| copy_json_containers(v) }
      else value
      end
    end

    # Coerce an ISO 8601 duration value (e.g. "PT0.2S", "P1DT6H2M1.5S")
    # to integer milliseconds. The wire format may either be a bare ISO
    # string in `value` or the structured `{ seconds, nanos }` proto-style
    # shape. Mirrors sdk-node Resolver#unwrapValue duration branch.
    def duration_to_millis(raw)
      case raw
      when Numeric
        raw.to_i
      when String
        # nil for a malformed value, so get() never returns the raw string or
        # a made-up number; Client#get_duration applies the default.
        Quonfig::Duration.parse_millis(raw)
      when Hash
        secs = (raw['seconds'] || raw[:seconds] || 0).to_f
        nanos = (raw['nanos'] || raw[:nanos] || 0).to_f
        ((secs * 1000) + (nanos / 1_000_000.0)).round
      else
        raw
      end
    end
  end
end
