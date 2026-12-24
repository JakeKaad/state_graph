module StateGraph
  # Wraps a single value in an Array without Kernel#Array's Hash-to-pairs coercion.
  module Collection
    class << self
      def wrap(value)
        case value
        when nil then []
        when Array then value
        else [ value ]
        end
      end

      def symbolize_keys(hash)
        raise ArgumentError, "Expected a Hash (got #{hash.class})" unless hash.is_a?(Hash)

        hash.transform_keys { |key| key.respond_to?(:to_sym) ? key.to_sym : key }
      end

      def deep_freeze(value)
        case value
        when Hash
          # @type var result: Hash[untyped, untyped]
          result = {}
          value.each do |key, entry|
            result[deep_freeze(key)] = deep_freeze(entry)
          end
          result.freeze
        when Array
          value.map { |entry| deep_freeze(entry) }.freeze
        when String
          value.frozen? ? value : value.dup.freeze
        when Data
          # @type var frozen_members: Hash[Symbol, untyped]
          frozen_members = {}
          changed = false
          value.to_h.each do |member, entry|
            frozen_entry = deep_freeze(entry)
            frozen_members[member] = frozen_entry
            changed = true unless frozen_entry.equal?(entry)
          end
          changed ? value.public_send(:with, **frozen_members) : value
        else
          value
        end
      end
    end
  end
end
