# frozen_string_literal: true

require 'test_helper'

# Context.for_read (qfg-hcu43.4) builds the read-path Context straight from
# the global and per-call tiers. It must be indistinguishable from the old
# path, Context.new(Client#merge_contexts(left, right)): same named contexts
# in the same order, same flattened lookups in the same order, same names.
class TestContextForRead < Minitest::Test
  MERGER = Quonfig::Client.allocate

  TIERS = [
    nil,
    {},
    { 'app' => { 'key' => 'api', 'role' => 'primary' } },
    { app: { key: 'api', role: 'primary' } },
    { 'user' => { 'key' => 'u1', 'plan' => 'free' }, 'app' => { 'key' => 'api' } },
    { user: { key: 'u2', 'plan' => 'pro', 3 => 'three' } },
    { 'user' => { 'key' => 'u3' }, user: { key: 'u4', country: 'US' } },
    { 'request' => { 'status' => 500, 'method' => 'GET', 'route' => 'configs' } },
    { 'a.b' => { 'c' => 1 }, 'a' => { 'b.c' => 2 } },
    { 'a' => { 'b.c' => 3 }, 'a.b' => { 'c' => 4 } },
    { 'legacy' => 'flat-value', 'other' => 7 },
    { 'user' => { 'key' => nil, 'list' => %w[x y], 'nested' => { 'k' => 'v' } } },
    { '' => { 'blank' => true } },
    { 42 => { 'n' => 1 } }
  ].freeze

  def test_for_read_matches_new_of_merged_for_every_tier_pair
    TIERS.each do |left|
      TIERS.each do |right|
        expected = Quonfig::Context.new(MERGER.send(:merge_contexts, left, right))
        actual = Quonfig::Context.for_read(left, right)
        label = "left=#{left.inspect} right=#{right.inspect}"

        assert_equal snapshot(expected), snapshot(actual), label
      end
    end
  end

  def test_flat_keys_are_interned_and_frozen
    a = Quonfig::Context.new('user' => { 'key' => 'u1' })
    b = Quonfig::Context.new(user: { key: 'u2' })

    ka = a.instance_variable_get(:@flattened).keys.first
    kb = b.instance_variable_get(:@flattened).keys.first

    assert_equal 'user.key', ka
    assert_equal 'user.key', kb
    assert_predicate ka, :frozen?
    assert_equal 'u2', b.get('user.key')
  end

  private

  def snapshot(ctx)
    contexts = ctx.contexts.map { |name, named| [name, named.name, named.to_h.to_a] }
    flattened = ctx.instance_variable_get(:@flattened).to_a
    [contexts, flattened]
  end
end
