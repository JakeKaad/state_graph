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

      def deep_freeze(value, seen = nil)
        return value.frozen? ? value : value.dup.freeze if value.is_a?(String)
        return value unless value.is_a?(Hash) || value.is_a?(Array) || value.is_a?(Set) || value.is_a?(Data) || value.is_a?(Struct)

        if seen.nil?
          # @type var table: Hash[untyped, untyped]
          table = {}
          seen = table.compare_by_identity
        end
        return seen[value] if seen.key?(value)

        case value
        when Hash
          # @type var result: Hash[untyped, untyped]
          result = {}
          seen[value] = result
          value.each do |key, entry|
            result[deep_freeze(key, seen)] = deep_freeze(entry, seen)
          end
          result.freeze
        when Array
          # @type var result: Array[untyped]
          result = []
          seen[value] = result
          value.each { |entry| result << deep_freeze(entry, seen) }
          result.freeze
        when Set
          result = Set.new
          seen[value] = result
          value.each { |entry| result.add(deep_freeze(entry, seen)) }
          result.freeze
        when Data
          # @type var frozen_members: Hash[Symbol, untyped]
          frozen_members = {}
          changed = false
          value.members.each do |member|
            entry = value.public_send(member)
            frozen_entry = deep_freeze(entry, seen)
            frozen_members[member] = frozen_entry
            changed = true unless frozen_entry.equal?(entry)
          end
          frozen_value = changed ? value.public_send(:with, **frozen_members) : value
          seen[value] = frozen_value
          frozen_value
        when Struct
          duped = value.dup
          seen[value] = duped
          value.members.each do |member|
            duped[member] = deep_freeze(value[member], seen)
          end
          duped.freeze
        else
          value
        end
      end
    end
  end
end
