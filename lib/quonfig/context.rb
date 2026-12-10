# frozen_string_literal: true

module Quonfig
  # Quonfig context: a two-level Hash (named-context → property → value) wrapped
  # for evaluator consumption. The Evaluator accepts either a plain Hash or a
  # Quonfig::Context — this class exists mostly to flatten lookups (`get`)
  # into the dotted "context-name.property" form criterion rules use.
  class Context
    BLANK_CONTEXT_NAME = ''

    class NamedContext
      attr_reader :name

      def initialize(name, hash)
        @name = name.to_s
        @hash = hash.transform_keys(&:to_s)
      end

      def to_h
        @hash
      end

      def key
        "#{@name}:#{@hash['key']}"
      end

      def merge!(other)
        other.each { |k, v| @hash[k.to_s] = v }
        self
      end
    end

    attr_reader :contexts

    def initialize(hash = {})
      @contexts = {}
      @flattened = {}

      raise ArgumentError, 'must be a Hash' unless hash.is_a?(Hash)

      hash.each { |name, values| add_named(name, values) }
    end

    # The Context a read evaluates against: +left+ (the global context) and
    # +right+ (the per-call context) combined as Client#merge_contexts does,
    # built straight from the two tiers without the merged Hash and its
    # copies. Identical to Context.new(merge_contexts(left, right)): a named
    # context in +right+ REPLACES the whole same-named context in +left+
    # (names compare as strings, qfg-2agi.24), the rest of +left+ keeps its
    # order and +right+ follows. Internal to the read path.
    def self.for_read(left, right)
      left_empty = left.nil? || left.empty?
      return EMPTY_FOR_READ if left_empty && (right.nil? || right.empty?)

      ctx = allocate
      ctx.send(:reset_fields)
      if left_empty
        right.each { |name, values| ctx.send(:add_named, name, values) }
      elsif right.nil? || right.empty?
        left.each { |name, values| ctx.send(:add_named, name, values) }
      else
        left.each { |name, values| ctx.send(:add_named, name, values) unless named_in?(right, name) }
        right.each_with_index do |(name, values), index|
          # merge_contexts lets a later same-named entry of +right+ replace an
          # earlier one.
          ctx.send(:add_named, name, values) unless named_after?(right, name, index)
        end
      end
      ctx
    end

    # True when +a+ and +b+ name the same context (+a.to_s == b.to_s+),
    # without allocating for String and Symbol names.
    # Shared by every read with no context at all. Frozen: never mutated.
    EMPTY_FOR_READ = new.tap { |c| c.contexts.freeze && c.instance_variable_get(:@flattened).freeze }.freeze
    private_constant :EMPTY_FOR_READ

    def self.same_name?(a, b)
      return a == b if a.instance_of?(String) && b.instance_of?(String)
      return a == b if a.instance_of?(Symbol) && b.instance_of?(Symbol)
      return a.name == b if a.instance_of?(Symbol) && b.instance_of?(String)
      return a == b.name if a.instance_of?(String) && b.instance_of?(Symbol)

      a.to_s == b.to_s
    end

    def self.named_in?(hash, name)
      hash.each_key { |other| return true if same_name?(other, name) }
      false
    end

    def self.named_after?(hash, name, index)
      i = 0
      hash.each_key do |other|
        return true if i > index && same_name?(other, name)

        i += 1
      end
      false
    end
    private_class_method :same_name?, :named_in?, :named_after?

    # Interned "name.key" Strings for String/Symbol names and keys, so
    # building a Context does not allocate one per property. Bounded:
    # past FLAT_KEY_CACHE_MAX distinct pairs, keys are built per call.
    FLAT_KEY_CACHE_MAX = 10_000
    FLAT_KEY_CACHE = Concurrent::Map.new
    FLAT_KEY_CACHE_SIZE = Concurrent::AtomicFixnum.new(0)
    private_constant :FLAT_KEY_CACHE, :FLAT_KEY_CACHE_SIZE

    def self.flat_key(name, key)
      return "#{name}.#{key}" unless internable?(name) && internable?(key)

      by_key = FLAT_KEY_CACHE[name]
      cached = by_key && by_key[key]
      return cached if cached

      flat = "#{name}.#{key}".freeze
      return flat if FLAT_KEY_CACHE_SIZE.value >= FLAT_KEY_CACHE_MAX

      by_key ||= FLAT_KEY_CACHE.compute_if_absent(name.frozen? ? name : name.dup.freeze) { Concurrent::Map.new }
      FLAT_KEY_CACHE_SIZE.increment if by_key.put_if_absent(key.frozen? ? key : key.dup.freeze, flat).nil?
      flat
    end

    def self.internable?(value)
      value.instance_of?(String) || value.instance_of?(Symbol)
    end
    private_class_method :internable?

    def blank?
      @contexts.empty?
    end

    def set(name, hash)
      @contexts[name.to_s] = NamedContext.new(name, hash)
      hash.each do |key, value|
        @flattened[Context.flat_key(name, key)] = value
      end
    end

    def get(property_key, scope: nil)
      property_key = "#{BLANK_CONTEXT_NAME}.#{property_key}" unless property_key.include?('.')
      @flattened[property_key]
    end

    def to_h
      @contexts.transform_values(&:to_h)
    end

    def to_s
      "#<Quonfig::Context:#{object_id} #{to_h}>"
    end

    def clear
      @contexts = {}
      @flattened = {}
    end

    def context(name)
      @contexts[name.to_s] || NamedContext.new(name, {})
    end

    # Concatenate each named context's `key` (or `trackingId`) value into
    # a stable identifier used for example-contexts dedupe. Mirrors
    # sdk-node's groupedKey: contexts that don't have a `key` property
    # contribute nothing — the resulting string is empty for "anonymous"
    # contexts so the example aggregator can drop them entirely.
    def grouped_key
      @contexts.values.map do |ctx|
        h = ctx.to_h
        v = h['key'] || h[:key] || h['trackingId'] || h[:trackingId]
        v&.to_s
      end.compact.reject(&:empty?).sort.join('|')
    end

    include Comparable

    def <=>(other)
      if other.is_a?(Quonfig::Context)
        to_h <=> other.to_h
      else
        super
      end
    end

    private

    def reset_fields
      @contexts = {}
      @flattened = {}
    end

    def add_named(name, values)
      unless values.is_a?(Hash)
        # Legacy shorthand — pre-named-contexts callers passed a flat Hash.
        values = { name => values }
        name = BLANK_CONTEXT_NAME
      end

      @contexts[name.to_s] = NamedContext.new(name, values)
      values.each do |key, value|
        @flattened[Context.flat_key(name, key)] = value
      end
    end
  end
end
