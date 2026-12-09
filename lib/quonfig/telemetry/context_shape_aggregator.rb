# frozen_string_literal: true

module Quonfig
  module Telemetry
    # Aggregates the set of context shapes observed during config
    # evaluation. Each unique (context-name, property, type) tuple is
    # stored once. On sync, the set is folded into a hash grouped by
    # context name and emitted as api-telemetry's `contextShapes` event.
    #
    # Matches the sdk-node/sdk-go JSON wire format — NOT the old
    # Prefab protobuf serialization.
    class ContextShapeAggregator
      class << self
        # Test-only switch for the "every shape already recorded" fast path
        # in #push (qfg-hcu43.4). The differential test runs the same
        # operations with it on and off and compares the flushed payloads.
        attr_accessor :fast_path
      end
      self.fast_path = true

      attr_reader :data, :fast_path_skips

      def initialize(max_shapes:)
        @max_shapes = max_shapes
        @data = Concurrent::Set.new
        reset_seen
        @fast_path_skips = 0
      end

      # Record every property of every named context in +context+.
      # +context+ may be a Quonfig::Context or a bare Hash
      # ({ 'user' => { 'key' => ..., 'email' => ... }, ... }).
      #
      # Fast path: when +context+ is a Quonfig::Context and every one of its
      # (name, key, type) shapes is already in this window's set, the push
      # would add nothing, so it returns before building any tuple.
      def push(context)
        return if @max_shapes <= 0
        return if context.nil?
        return if @data.size >= @max_shapes

        if self.class.fast_path && context.is_a?(Quonfig::Context) && all_seen?(context)
          @fast_path_skips += 1
          return
        end

        each_named_context(context) do |name, hash|
          next unless hash.is_a?(Hash)

          hash.each_pair do |key, value|
            next if @data.size >= @max_shapes

            name_s = name.to_s
            key_s = key.to_s
            type = Quonfig::Telemetry::ContextShape.field_type_number(value)
            @data.add [name_s, key_s, type]
            mark_seen(name_s, key_s, type)
          end
        end
      end

      # Fold the raw tuples into { name => { key => type, ... }, ... }.
      # Clears the underlying set.
      def prepare_data
        duped = @data.dup
        @data.clear
        reset_seen

        duped.each_with_object({}) do |(name, key, type), acc|
          acc[name] ||= {}
          acc[name][key] = type
        end
      end

      # Drain accumulated shapes into a single telemetry event payload,
      # matching api-telemetry's ContextShapesSchema. Returns +nil+ when
      # there is nothing to ship — the reporter should skip empty events.
      def drain_event
        return nil if @data.empty?

        shapes = prepare_data.map do |name, field_types|
          { 'name' => name, 'fieldTypes' => field_types }
        end

        { 'contextShapes' => { 'shapes' => shapes } }
      end

      private

      # @seen mirrors @data as name => key => type => true, so the fast path
      # can test membership without allocating a tuple. It holds only shapes
      # added to @data in the current window; @seen_count counts them.
      def reset_seen
        @seen = Concurrent::Map.new
        @seen_count = Concurrent::AtomicFixnum.new(0)
      end

      def mark_seen(name, key, type)
        by_key = @seen.compute_if_absent(name) { Concurrent::Map.new }
        types = by_key.compute_if_absent(key) { Concurrent::Map.new }
        @seen_count.increment if types.put_if_absent(type, true).nil?
      end

      def all_seen?(context)
        # Shapes removed from @data other than by prepare_data leave @seen
        # stale: start it again and take the full path.
        if @data.size < @seen_count.value
          reset_seen
          return false
        end

        seen = @seen
        context.contexts.each do |name, named|
          hash = named.respond_to?(:to_h) ? named.to_h : named
          by_key = name.instance_of?(String) && hash.is_a?(Hash) ? seen[name] : nil
          return false if by_key.nil?

          hash.each do |key, value|
            types = key.instance_of?(String) ? by_key[key] : nil
            return false if types.nil?
            return false unless types.key?(Quonfig::Telemetry::ContextShape.field_type_number(value))
          end
        end
        true
      end

      def each_named_context(context)
        if context.respond_to?(:contexts)
          # Quonfig::Context — each_pair yields (name, NamedContext)
          context.contexts.each_pair do |name, named|
            yield name, (named.respond_to?(:to_h) ? named.to_h : named)
          end
        elsif context.is_a?(Hash)
          context.each_pair do |name, values|
            values = { name.to_s => values } unless values.is_a?(Hash)
            yield name, values
          end
        end
      end
    end
  end
end
