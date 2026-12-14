# frozen_string_literal: true

require 'yaml'

# Expectation loading and the per-tick expectation step for the cross-SDK chaos
# harness, shared by the default suite (chaos/test_chaos.rb) and the
# failover/ordering suite (chaos/failover_chaos.rb). Pure: no toxiproxy, no
# client, so it is unit-tested in test/test_chaos_expectations.rb.
#
# Contract: integration-test-data chaos/README.md "Timeline rules (every
# harness)" and scenario.schema.json (qfg-goi1.7).

module Quonfig
  module Chaos
    module Expectations
      # A scenario expectation the schema would reject. Fails the run, never a
      # warning.
      class InvalidExpectationError < StandardError; end
      class UnknownKeyError < InvalidExpectationError; end

      # Every key an expectation may carry (mirrors the ITD schema's
      # additionalProperties: false). Anything else fails the run (rule 4).
      KNOWN_KEYS = %w[within_ms assert must_hold_for_ms after_ms not_applicable].freeze

      # not_applicable (Timeline rule 5, ITD v2026.12.14): exactly these keys,
      # both required; +when+ is an enum.
      NOT_APPLICABLE_KEYS = %w[when reason].freeze
      NOT_APPLICABLE_WHEN = %w[no_client_object_while_init_pending].freeze

      module_function

      # Parse one scenario YAML file and reject unknown expectation keys.
      # A YAML syntax error raises Psych::SyntaxError; an unknown key raises
      # UnknownKeyError naming the key, and a malformed not_applicable raises
      # InvalidExpectationError. None is a warning.
      def load_scenario_file(path)
        doc = YAML.safe_load_file(path, aliases: true)
        validate_keys!(doc, path)
        doc
      end

      def validate_keys!(doc, source)
        return unless doc.is_a?(Hash)

        (doc['tests'] || []).each do |run|
          (run['expectations'] || []).each_with_index do |exp, i|
            where = "#{source}: test #{run['name'].inspect} exp[#{i}]"
            unknown = (exp || {}).keys.map(&:to_s) - KNOWN_KEYS
            unless unknown.empty?
              raise UnknownKeyError,
                    "#{where}: unknown expectation key(s) #{unknown.join(', ')} (allowed: #{KNOWN_KEYS.join(', ')})"
            end

            validate_not_applicable!(exp['not_applicable'], where) if exp.key?('not_applicable')
          end
        end
      end

      def validate_not_applicable!(na, where)
        raise InvalidExpectationError, "#{where}: not_applicable must be an object with when and reason, got #{na.inspect}" unless na.is_a?(Hash)

        unknown = na.keys.map(&:to_s) - NOT_APPLICABLE_KEYS
        unless unknown.empty?
          raise UnknownKeyError,
                "#{where}: unknown not_applicable key(s) #{unknown.join(', ')} (allowed: #{NOT_APPLICABLE_KEYS.join(', ')})"
        end
        unless NOT_APPLICABLE_WHEN.include?(na['when'])
          raise InvalidExpectationError,
                "#{where}: not_applicable.when #{na['when'].inspect} is not one of #{NOT_APPLICABLE_WHEN.join(', ')}"
        end
        return if na['reason'].is_a?(String) && !na['reason'].strip.empty?

        raise InvalidExpectationError, "#{where}: not_applicable.reason must be a non-empty string, got #{na['reason'].inspect}"
      end

      # +skip_only+ marks an expression whose every leaf is unevaluable by this
      # rig (server_metric): SKIPPED is decided by shape, not time.
      #
      # not_applicable bookkeeping (Timeline rule 5): +applicable+ turns true
      # the first tick the runner holds a client object while initState() is
      # 'pending'; +na_ticks+ counts ticks that were not applicable.
      def new_state(idx, exp, skip_only: false)
        {
          idx: idx, exp: exp, passed: false, failed: false, skipped: false,
          not_applicable: false, applicable: false, na_ticks: 0,
          skip_only: skip_only, hit_at: nil, held_since: nil, passed_at: nil,
          last_reason: '', skipped_leaves: []
        }
      end

      def after_ms(exp)
        (exp['after_ms'] || 0).to_i
      end

      def terminal?(state)
        state[:passed] || state[:failed] || state[:skipped] || state[:not_applicable]
      end

      # :pass, :fail, :skip or :not_applicable. A state that is not terminal
      # yet reads :fail (call finalize first).
      def outcome(state)
        return :skip if state[:skipped]
        return :pass if state[:passed]
        return :not_applicable if state[:not_applicable]

        :fail
      end

      def not_applicable_reason(state)
        na = state[:exp]['not_applicable']
        na.is_a?(Hash) ? na['reason'].to_s : ''
      end

      # Advance one expectation by one tick. +elapsed_ms+ is ms since t=0,
      # +now_ms+ a monotonic-enough clock for the hold. +client_present+ and
      # +init_state+ are the runner's view this tick: whether it holds a client
      # object, and its tracked initState(). Read them together, so a runner
      # never reports a client while still 'pending' after init returned. The
      # block evaluates the assert and returns [status, reason, skipped_leaves],
      # status one of :pass, :fail or :skip.
      #
      # Rule 1: while elapsed < after_ms the block is not called, no hold
      # starts, nothing is terminal. within_ms is unchanged: the hold must
      # complete by it. A skip-only expression is SKIPPED regardless of
      # after_ms (shape-based; its evaluation reads no probe state).
      #
      # Rule 5 (not_applicable, when: no_client_object_while_init_pending): a
      # tick with no client object while 'pending' is not applicable: the block
      # is not called, the hold neither starts nor resets, it is not a failure.
      # Any tick with a client object while 'pending' makes the expectation
      # applicable, and it is evaluated normally for the rest of the window. At
      # within_ms, a hold that never completed is NOT_APPLICABLE if the
      # expectation never became applicable and at least one tick was not
      # applicable (the declared state was observed, not assumed); otherwise
      # FAIL.
      def step(state, elapsed_ms, now_ms, client_present: true, init_state: 'returned')
        return state if terminal?(state)

        exp = state[:exp]
        if !state[:skip_only] && elapsed_ms < after_ms(exp)
          state[:last_reason] = "pending: elapsed #{elapsed_ms}ms < after_ms #{after_ms(exp)}ms"
          return state
        end

        if exp['not_applicable'] && !state[:applicable]
          pending = init_state == 'pending'
          if pending && client_present
            state[:applicable] = true
          elsif pending && !client_present
            state[:na_ticks] += 1
            state[:last_reason] = 'not applicable this tick: no client object while initState() is pending'
            past_window!(state, elapsed_ms)
            return state
          end
        end

        status, reason, leaves = yield
        state[:last_reason] = reason.to_s
        state[:skipped_leaves] = leaves || []
        if status == :skip
          state[:skipped] = true
          return state
        end

        if status == :pass
          if state[:held_since].nil?
            state[:held_since] = now_ms
            state[:hit_at] = elapsed_ms
          end
          hold_for = (exp['must_hold_for_ms'] || 0).to_i
          if hold_for <= 0 || (now_ms - state[:held_since]) >= hold_for
            state[:passed] = true
            state[:passed_at] = elapsed_ms
          end
        else
          state[:held_since] = nil
        end
        past_window!(state, elapsed_ms)
        state
      end

      # Past within_ms without a completed hold: NOT_APPLICABLE or FAIL.
      def past_window!(state, elapsed_ms)
        return if state[:passed] || elapsed_ms <= state[:exp]['within_ms'].to_i

        settle!(state)
      end

      # Wall clock ran out: settle anything not yet terminal.
      def finalize(state)
        settle!(state) unless terminal?(state)
        state
      end

      def settle!(state)
        if state[:exp]['not_applicable'] && !state[:applicable] && state[:na_ticks].positive?
          state[:not_applicable] = true
        else
          state[:failed] = true
        end
      end

      # One-line outcome for the run log. A PASS names when the hold started
      # (hit) and when it completed, so an anchored row is visibly anchored.
      def describe(state)
        exp = state[:exp]
        label = "exp[#{state[:idx]}] after=#{after_ms(exp)}ms within=#{exp['within_ms']}ms " \
                "hold=#{exp['must_hold_for_ms'] || 0}ms: #{exp['assert']}"
        if state[:skipped]
          "SKIP  #{label} — #{state[:last_reason]}"
        elsif state[:not_applicable]
          "NOT_APPLICABLE  #{label} — no client object while initState() was pending " \
            "(#{state[:na_ticks]} tick(s)), never evaluated: #{not_applicable_reason(state)}"
        elsif state[:passed]
          partial = (state[:skipped_leaves] || []).map { |leaf| " [SKIPPED leaf: #{leaf}]" }.join
          "PASS  #{label} (hit at #{state[:hit_at]}ms, passed at #{state[:passed_at]}ms)#{partial}"
        else
          "FAIL  #{label} — last: #{state[:last_reason]}"
        end
      end
    end
  end
end
