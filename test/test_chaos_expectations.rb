# frozen_string_literal: true

require 'tmpdir'
require_relative 'test_helper'
require_relative '../chaos/expressions'
require_relative '../chaos/expectations'

# qfg-goi1.10.35 (contract: ITD v2026.10.16.2 chaos/README.md "Timeline
# rules"): an expectation with after_ms is not evaluated, cannot start a hold,
# cannot PASS and is not terminal before after_ms; the loaders reject unknown
# expectation keys, naming the key.
class TestChaosExpectations < Minitest::Test
  E = Quonfig::Chaos::Expectations

  def state(exp)
    E.new_state(0, exp)
  end

  def tick(st, elapsed, status = :pass, reason = 'r')
    calls = 0
    E.step(st, elapsed, 1_000_000 + elapsed) do
      calls += 1
      [status, reason, []]
    end
    calls
  end

  def test_after_ms_true_at_elapsed_zero_is_pending_not_pass
    st = state('assert' => 'x', 'within_ms' => 5000, 'after_ms' => 1000)

    calls = tick(st, 0)

    assert_equal 0, calls, 'assert must not be evaluated before after_ms'
    refute st[:passed], 'PASS before after_ms'
    refute E.terminal?(st)
    assert_nil st[:held_since], 'hold started before after_ms'
  end

  def test_after_ms_passes_once_reached
    st = state('assert' => 'x', 'within_ms' => 5000, 'after_ms' => 1000)
    tick(st, 0)
    tick(st, 999)
    refute st[:passed]

    tick(st, 1000)

    assert st[:passed]
    assert_equal 1000, st[:hit_at]
  end

  def test_after_ms_hold_starts_at_after_ms_and_must_complete
    st = state('assert' => 'x', 'within_ms' => 3000, 'after_ms' => 1000, 'must_hold_for_ms' => 1500)
    tick(st, 500)
    tick(st, 1000)
    assert_equal 1000, st[:hit_at]
    tick(st, 2000)
    refute st[:passed]
    tick(st, 2500)

    assert st[:passed]
  end

  def test_false_sample_resets_hold_and_fails_past_within
    st = state('assert' => 'x', 'within_ms' => 3000, 'after_ms' => 1000, 'must_hold_for_ms' => 1500)
    tick(st, 1000)
    tick(st, 2000, :fail)
    assert_nil st[:held_since]
    tick(st, 2500)
    assert_equal 2500, st[:hit_at]
    tick(st, 3001)

    assert st[:failed]
    refute st[:passed]
  end

  def test_fails_past_within_without_after_ms
    st = state('assert' => 'x', 'within_ms' => 1000)
    tick(st, 1001, :fail)

    assert st[:failed]
  end

  def test_server_metric_with_after_ms_reports_skipped
    expr = "server_metric('quonfig_subscriber_lag_seconds') == 0"
    st = state('assert' => expr, 'within_ms' => 5000, 'after_ms' => 1000)
    st[:skip_only] = Quonfig::Chaos::Expressions.skip_only?(expr)

    E.step(st, 0, 0) do
      r = Quonfig::Chaos::Expressions.evaluate(expr, nil)
      [r.status, r.reason, r.skipped]
    end

    assert st[:skipped]
    refute st[:passed]
    assert_match(/SKIPPED/, st[:last_reason])
  end

  def test_skip_only_is_shape_based
    sm = "server_metric('a') == 0"

    assert Quonfig::Chaos::Expressions.skip_only?(sm)
    assert Quonfig::Chaos::Expressions.skip_only?("#{sm} AND server_metric('b') < 3")
    refute Quonfig::Chaos::Expressions.skip_only?("#{sm} AND client.connectionState() == 'connected'")
    refute Quonfig::Chaos::Expressions.skip_only?("client.connectionState() == 'connected'")
  end

  def write_scenario(dir, exp_yaml)
    path = File.join(dir, 'x.yaml')
    File.write(path, <<~YAML)
      tests:
        - name: unknown key probe
          setup: {}
          chaos: []
          expectations:
      #{exp_yaml}
    YAML
    path
  end

  def test_loader_rejects_unknown_expectation_key_naming_it
    Dir.mktmpdir do |dir|
      path = write_scenario(dir, <<~Y.gsub(/^/, '      '))
        - within_ms: 1000
          not_before_ms: 500
          assert: "client.ready() == true"
      Y

      err = assert_raises(E::UnknownKeyError) { E.load_scenario_file(path) }
      assert_match(/not_before_ms/, err.message)
      assert_match(/exp\[0\]/, err.message)
    end
  end

  def test_loader_accepts_the_four_known_keys
    Dir.mktmpdir do |dir|
      path = write_scenario(dir, <<~Y.gsub(/^/, '      '))
        - within_ms: 1000
          after_ms: 500
          must_hold_for_ms: 100
          assert: "client.ready() == true"
      Y

      doc = E.load_scenario_file(path)
      assert_equal 500, doc['tests'][0]['expectations'][0]['after_ms']
    end
  end
  # ----- not_applicable (ITD v2026.12.14 chaos/README.md Timeline rule 5) -----

  NA_REASON = 'ruby Client.new is the init call and returns no client object until init decides'
  CASE7 = "client.initState() == 'pending' AND client.getString('k', 'CODE-DEFAULT') == 'CODE-DEFAULT'"

  def case7(with_key: true)
    exp = { 'assert' => CASE7, 'within_ms' => 5000, 'must_hold_for_ms' => 4500 }
    exp['not_applicable'] = { 'when' => 'no_client_object_while_init_pending', 'reason' => NA_REASON } if with_key
    state(exp)
  end

  # One tick with the runner's view of the world: +client+ is whether it holds
  # a client object, +init+ the runner-tracked initState().
  def na_tick(st, elapsed, client:, init:, status: :pass)
    calls = 0
    E.step(st, elapsed, 1_000_000 + elapsed, client_present: client, init_state: init) do
      calls += 1
      [status, "r#{elapsed}", []]
    end
    calls
  end

  def test_key_present_never_a_client_while_pending_is_not_applicable
    st = case7
    (0..5000).step(250) do |t|
      assert_equal 0, na_tick(st, t, client: false, init: 'pending'), 'a not-applicable tick must not evaluate'
      assert_nil st[:held_since], 'a not-applicable tick must not start a hold'
      refute E.terminal?(st), "terminal at #{t}ms, before within_ms"
    end
    # Init returns after the restore: a client now, but no longer pending.
    na_tick(st, 5250, client: true, init: 'returned', status: :fail)

    assert st[:not_applicable], 'never a client while pending: NOT_APPLICABLE at within_ms'
    assert E.terminal?(st)
    refute st[:passed], 'NOT_APPLICABLE is never a PASS'
    refute st[:failed], 'NOT_APPLICABLE is not a FAIL'
    refute st[:skipped], 'NOT_APPLICABLE is never labelled SKIPPED'
    assert_equal :not_applicable, E.outcome(st)
    line = E.describe(st)
    assert_match(/\ANOT_APPLICABLE /, line)
    assert_includes line, NA_REASON, 'NOT_APPLICABLE prints the reason from the YAML'
    refute_match(/SKIP|PASS/, line.split.first)
  end

  def test_not_applicable_tick_neither_starts_nor_resets_the_hold
    exp = { 'assert' => 'x', 'within_ms' => 5000, 'must_hold_for_ms' => 1000,
            'not_applicable' => { 'when' => 'no_client_object_while_init_pending', 'reason' => NA_REASON } }
    st = state(exp)
    # Not pending, so not a not-applicable tick: evaluated, the hold starts.
    assert_equal 1, na_tick(st, 0, client: false, init: 'returned')
    assert_equal 0, st[:hit_at]
    # No client while pending: not applicable, so the hold is neither reset
    # (the block would answer :fail) nor restarted.
    assert_equal 0, na_tick(st, 500, client: false, init: 'pending', status: :fail)
    assert_equal 1_000_000, st[:held_since]
    na_tick(st, 1000, client: false, init: 'returned')

    assert st[:passed]
  end

  def test_key_present_client_while_pending_evaluates_normally_pass
    st = case7
    (0..4500).step(250) { |t| na_tick(st, t, client: true, init: 'pending') }

    assert st[:passed]
    refute st[:not_applicable]
    assert_equal :pass, E.outcome(st)
    assert_match(/\APASS /, E.describe(st))
  end

  def test_key_present_client_while_pending_evaluates_normally_fail
    st = case7
    # Applicable from the first tick (the runner holds a client while pending),
    # then the getter answers wrong for the rest of the window.
    na_tick(st, 0, client: true, init: 'pending', status: :fail)
    (250..5000).step(250) { |t| na_tick(st, t, client: false, init: 'pending', status: :fail) }
    na_tick(st, 5250, client: true, init: 'returned', status: :fail)

    assert st[:failed], 'once applicable, a hold that never completes is a FAIL'
    refute st[:not_applicable]
    assert_equal :fail, E.outcome(st)
    assert_match(/\AFAIL /, E.describe(st))
  end

  def test_key_present_applicable_window_evaluates_ticks_without_a_client
    st = case7
    na_tick(st, 0, client: true, init: 'pending')
    # Applicable for the whole window: a later tick with no client is evaluated.
    assert_equal 1, na_tick(st, 250, client: false, init: 'pending', status: :fail)
    assert_nil st[:held_since]
  end

  def test_key_absent_no_client_is_evaluated_and_fails
    st = case7(with_key: false)
    (0..5000).step(250) do |t|
      assert_equal 1, na_tick(st, t, client: false, init: 'pending', status: :fail)
    end
    na_tick(st, 5250, client: true, init: 'returned', status: :fail)

    assert st[:failed]
    refute st[:not_applicable]
    assert_equal :fail, E.outcome(st)
  end

  def test_finalize_at_wall_clock_end
    na = case7
    na_tick(na, 0, client: false, init: 'pending')
    E.finalize(na)
    assert_equal :not_applicable, E.outcome(na)

    plain = case7(with_key: false)
    na_tick(plain, 0, client: false, init: 'pending', status: :fail)
    E.finalize(plain)
    assert_equal :fail, E.outcome(plain)
  end

  def test_loader_accepts_not_applicable
    Dir.mktmpdir do |dir|
      path = write_scenario(dir, <<~Y.gsub(/^/, '      '))
        - within_ms: 5000
          must_hold_for_ms: 4500
          assert: "client.initState() == 'pending'"
          not_applicable:
            when: no_client_object_while_init_pending
            reason: "no client object while init is pending"
      Y

      doc = E.load_scenario_file(path)
      assert_equal 'no_client_object_while_init_pending', doc['tests'][0]['expectations'][0]['not_applicable']['when']
    end
  end

  def assert_loader_rejects(na_yaml, pattern)
    Dir.mktmpdir do |dir|
      path = write_scenario(dir, <<~Y.gsub(/^/, '      '))
        - within_ms: 5000
          assert: "client.initState() == 'pending'"
          not_applicable:
        #{na_yaml}
      Y

      err = assert_raises(E::InvalidExpectationError) { E.load_scenario_file(path) }
      assert_match(pattern, err.message)
      assert_match(/exp\[0\]/, err.message)
    end
  end

  def test_loader_rejects_unknown_when
    assert_loader_rejects("    when: sometimes\n    reason: \"r\"", /when.*sometimes/)
  end

  def test_loader_rejects_missing_reason
    assert_loader_rejects('    when: no_client_object_while_init_pending', /reason/)
  end

  def test_loader_rejects_blank_reason
    assert_loader_rejects("    when: no_client_object_while_init_pending\n    reason: \"   \"", /reason/)
  end

  def test_loader_rejects_missing_when
    assert_loader_rejects('    reason: "r"', /when/)
  end

  def test_loader_rejects_extra_key_inside_not_applicable
    assert_loader_rejects("    when: no_client_object_while_init_pending\n    reason: \"r\"\n    until: later", /until/)
  end

  def test_loader_rejects_non_object_not_applicable
    Dir.mktmpdir do |dir|
      path = write_scenario(dir, <<~Y.gsub(/^/, '      '))
        - within_ms: 5000
          assert: "client.initState() == 'pending'"
          not_applicable: true
      Y

      err = assert_raises(E::InvalidExpectationError) { E.load_scenario_file(path) }
      assert_match(/not_applicable/, err.message)
    end
  end

  def test_unknown_key_error_is_an_invalid_expectation_error
    assert_operator E::UnknownKeyError, :<, E::InvalidExpectationError
  end
end
