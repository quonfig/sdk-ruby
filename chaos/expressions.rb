# frozen_string_literal: true

# Expression evaluator for the cross-SDK chaos harness (qfg-47c2.25).
#
# Extracted from chaos/test_chaos.rb so the expression vocabulary can be
# unit-tested without booting toxiproxy or api-delivery (see
# test/test_chaos_expressions.rb). A +probe+ is any object answering
# #snapshot, #sdk_metric(name, labels) and #log_matches(level, regex).
# #sdk_metric returns nil for a metric name the probe does not implement.

module Quonfig
  module Chaos
    module Expressions
      module_function

      # Why server_metric(...) is not evaluated by this rig (Decision 6 in
      # project/sdk-quality-check/META-ANALYSIS.md): api-delivery exports its
      # metrics only by OTLP push, so there is nothing to scrape from here.
      SERVER_METRIC_SKIP_REASON =
        'server-side metric; api-delivery exports via OTLP only, no scrape endpoint ' \
        'in the rig; covered by staging drill qfg-47c2.19 and the QuonfigSubscriberLagHigh alert'

      # Why a client.<getter> leaf fails when the runner holds no client object
      # (ITD chaos/README.md Timeline rule 5).
      NO_CLIENT_REASON = 'no client object yet (init call has not returned)'

      Result = Struct.new(:status, :reason, :skipped) do
        def pass?
          status == :pass
        end
      end

      RE_CONN_STATE_EQ = /\Aclient\.connectionState\(\)\s*(==|!=)\s*'([^']+)'\z/
      RE_FALLBACK_EQ   = /\Aclient\.fallbackPollerActive\(\)\s*==\s*(true|false)\z/
      RE_PROC_ALIVE_EQ = /\Aclient\.processStillAlive\(\)\s*==\s*(true|false)\z/
      RE_LAST_REFRESH  = /\Aclient\.lastSuccessfulRefresh\(\)\s*(>=|>|<=|<|==)\s*\(now\(\)\s*-\s*(\d+)\)\z/
      # One optional label: layer='1' (worker_restart_total) or
      # callback='on_config_update' (callback_errors_total).
      RE_SDK_METRIC    = /\Aclient\.sdkMetric\(\s*'([^']+)'\s*(?:,\s*(layer|callback)=\s*'([^']+)'\s*)?\)\s*(>=|<=|==|!=|<|>)\s*(\d+)\z/
      RE_SERVER_METRIC = /\Aserver_metric\(\s*'([^']+)'\s*\)\s*(>=|<=|==|!=|<|>)\s*(\d+)\z/
      RE_INIT_STATE    = /\Aclient\.initState\(\)\s*(==|!=)\s*'([^']+)'\z/
      RE_READY         = /\Aclient\.ready\(\)\s*==\s*(true|false)\z/
      RE_READY_EVENTS  = /\Aclient\.readyEventCount\(\)\s*(>=|<=|==|!=|<|>)\s*(\d+)\z/
      RE_GET_STRING    = /\Aclient\.getString\(\s*'([^']*)'\s*,\s*'([^']*)'\s*\)\s*(==|!=)\s*'([^']*)'\z/
      RE_SDK_LOG       = %r{\Aclient\.sdkLog\(\s*'([^']+)'\s*,\s*/(.+)/i\s*\)\s*(>=|<=|==|!=|<|>)\s*(\d+)\z}

      def split_outside_quotes(expr, sep)
        out = []
        in_sq = false
        in_re = false
        start = 0
        i = 0
        while i < expr.length
          c = expr[i]
          if c == "'" && !in_re
            in_sq = !in_sq
          elsif c == '/' && !in_sq
            in_re = !in_re
          end
          if !in_sq && !in_re && expr[i, sep.length] == sep
            out << expr[start...i]
            start = i + sep.length
            i += sep.length
            next
          end
          i += 1
        end
        out << expr[start..]
        out
      end

      def compare(op, a, b)
        case op
        when '==' then a == b
        when '!=' then a != b
        when '<'  then a < b
        when '<=' then a <= b
        when '>'  then a > b
        when '>=' then a >= b
        else false
        end
      end

      def eval_leaf(expr, probe)
        expr = expr.strip
        if (m = RE_CONN_STATE_EQ.match(expr))
          op = m[1]
          want = m[2]
          snap = probe.snapshot
          got = snap[:conn_state]
          ok = op == '==' ? got == want : got != want
          return [ok, "connectionState=#{got} #{op} #{want}"]
        end
        if (m = RE_FALLBACK_EQ.match(expr))
          want = m[1] == 'true'
          got = probe.snapshot[:fallback_active]
          return [got == want, "fallbackPollerActive=#{got} want #{want}"]
        end
        if (m = RE_PROC_ALIVE_EQ.match(expr))
          want = m[1] == 'true'
          alive = !probe.snapshot[:process_crashed]
          return [alive == want, "processStillAlive=#{alive} want #{want}"]
        end
        if (m = RE_LAST_REFRESH.match(expr))
          op  = m[1]
          ago = m[2].to_i
          last = probe.snapshot[:last_refresh_ms]
          threshold = (Time.now.to_f * 1000).to_i - ago
          ok = compare(op, last, threshold)
          return [ok, "lastSuccessfulRefresh=#{last} #{op} (now()-#{ago})=#{threshold}"]
        end
        if (m = RE_SDK_METRIC.match(expr))
          metric = m[1]
          label = m[2]
          label_value = m[3]
          op = m[4]
          want = m[5].to_f
          labels = label ? { label => label_value } : {}
          got = probe.sdk_metric(metric, labels)
          # Unknown metric (or no client to read it from) fails loudly, never a
          # silent 0 (qfg-goi1.2.21).
          return [false, "unknown sdkMetric \"#{metric}\": the chaos probe does not implement it (or has no SDK client yet)"] if got.nil?

          ok = compare(op, got, want)
          shown = label ? ",#{label}=#{label_value}" : ''
          return [ok, "sdkMetric(#{metric}#{shown})=#{got} #{op} #{want}"]
        end
        # Init-failure vocabulary (ITD chaos/README "Init-failure vocabulary").
        if (m = RE_INIT_STATE.match(expr))
          got = probe.init_state
          ok = m[1] == '==' ? got == m[2] : got != m[2]
          return [ok, "initState=#{got} #{m[1]} #{m[2]}"]
        end
        if (m = RE_READY.match(expr))
          want = m[1] == 'true'
          got = probe.sdk_ready
          return [false, "ready(): #{NO_CLIENT_REASON}"] if got.nil?

          return [got == want, "ready=#{got} want #{want}"]
        end
        if (m = RE_READY_EVENTS.match(expr))
          got = probe.ready_event_count
          return [compare(m[1], got, m[2].to_i), "readyEventCount=#{got} #{m[1]} #{m[2]}"]
        end
        if (m = RE_GET_STRING.match(expr))
          # No client object: the leaf fails. The probe never answers the
          # caller's default on the SDK's behalf (Timeline rule 5).
          return [false, "getString(#{m[1]}): #{NO_CLIENT_REASON}"] unless probe.client?

          got = probe.get_string(m[1], m[2])
          ok = m[3] == '==' ? got == m[4] : got != m[4]
          return [ok, "getString(#{m[1]})=#{got.inspect} #{m[3]} #{m[4].inspect}"]
        end
        if (m = RE_SERVER_METRIC.match(expr))
          # Explicit SKIP, never a silent 0 (qfg-goi1.1.3, Decision 6).
          return [:skip, "server_metric(#{m[1]}) #{m[2]} #{m[3]}: #{SERVER_METRIC_SKIP_REASON}"]
        end

        if (m = RE_SDK_LOG.match(expr))
          level = m[1]
          pattern = m[2]
          op = m[3]
          want = m[4].to_f
          regex = Regexp.new(pattern, Regexp::IGNORECASE)
          got = probe.log_matches(level, regex).to_f
          ok = compare(op, got, want)
          return [ok, "sdkLog(#{level},/#{pattern}/i)=#{got} #{op} #{want}"]
        end
        [false, "unrecognized expression: #{expr}"]
      end

      # Evaluate +expr+ against +probe+. Returns a Result whose +status+ is
      # :pass, :fail or :skip. A skipped leaf is neutral in a compound: an AND
      # passes when every non-skipped leaf passes, an OR passes only when a
      # non-skipped leaf passes, and a compound whose leaves are all skipped is
      # itself skipped. +skipped+ lists every skipped leaf with its reason.
      def evaluate(expr, probe)
        expr = expr.to_s.strip
        return Result.new(:pass, '', []) if expr.empty?

        return combine(:or, split_outside_quotes(expr, ' OR ').map { |p| evaluate(p, probe) }) if expr.include?(' OR ')
        return combine(:and, split_outside_quotes(expr, ' AND ').map { |p| evaluate(p, probe) }) if expr.include?(' AND ')

        ok, why = eval_leaf(expr, probe)
        return Result.new(:skip, "SKIPPED #{why}", [why]) if ok == :skip

        Result.new(ok ? :pass : :fail, why, [])
      end

      # True when every leaf of +expr+ is a server_metric(...) the rig cannot
      # evaluate, i.e. evaluate() would return :skip for any probe. Static:
      # reads no probe state, so the SKIPPED outcome is decided by shape.
      def skip_only?(expr)
        expr = expr.to_s.strip
        return false if expr.empty?
        return split_outside_quotes(expr, ' OR ').all? { |p| skip_only?(p) } if expr.include?(' OR ')
        return split_outside_quotes(expr, ' AND ').all? { |p| skip_only?(p) } if expr.include?(' AND ')

        RE_SERVER_METRIC.match?(expr)
      end

      def combine(kind, results)
        skipped = results.flat_map(&:skipped)
        live = results.reject { |r| r.status == :skip }
        return Result.new(:skip, "SKIPPED #{skipped.join(' | ')}", skipped) if live.empty?

        label = kind == :or ? 'OR' : 'AND'
        ok = kind == :or ? live.any?(&:pass?) : live.all?(&:pass?)
        return Result.new(:pass, '', skipped) if ok

        reasons = kind == :or ? live.map(&:reason) : [live.find { |r| !r.pass? }.reason]
        Result.new(:fail, "#{label}: #{reasons.join(' | ')}", skipped)
      end
    end
  end
end
