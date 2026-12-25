require "json"

module StateGraph
  module Checkpointers
    # Safe, type-tagged JSON serializer dispatching polymorphically via #as_json / .from_h
    # against an explicit allowlist (built-in StateGraph types + caller-registered types:).
    # Avoids Marshal.load and dynamic constant lookup for safe cross-pod deserialization.
    class JsonSerializer
      TYPE_KEY = "__sg_type__".freeze

      BUILT_IN_TYPES = {
        "State" => StateGraph::State,
        "Prompt" => StateGraph::Prompt,
        "Message" => StateGraph::Message,
        "ToolCall" => StateGraph::ToolCall,
        "Thinking" => StateGraph::Thinking,
        "Usage" => StateGraph::Usage,
        "Send" => StateGraph::Send
      }.freeze

      def initialize(types: [])
        # @type var data_types: Hash[String, untyped]
        data_types = {}
        # @type var custom_types: Hash[String, untyped]
        custom_types = {}

        Collection.wrap(types).each do |klass|
          register_type!(klass, data_types: data_types, custom_types: custom_types)
        end

        @data_types = data_types.freeze
        @custom_types = custom_types.freeze
        freeze
      end

      def dump(value)
        JSON.generate(encode_value(value))
      rescue CheckpointError
        raise
      rescue JSON::GeneratorError, StandardError => e
        raise CheckpointError.new("Failed to serialize checkpoint payload: #{e.message}", cause_error: e)
      end

      def load(payload)
        raise CheckpointError, "Serialized payload must be a JSON String" unless payload.is_a?(String)

        decode_value(JSON.parse(payload))
      rescue CheckpointError
        raise
      rescue StandardError => e
        raise CheckpointError.new("Failed to deserialize checkpoint payload: #{e.message}", cause_error: e)
      end

      private

      attr_reader :data_types, :custom_types

      def register_type!(klass, data_types:, custom_types:)
        class_name = klass.is_a?(Class) ? klass.name : nil
        if klass.is_a?(Class) && !class_name.nil? && klass.respond_to?(:from_h) && custom_as_json_defined?(klass)
          custom_types[class_name] = klass
        elsif klass.is_a?(Class) && !class_name.nil? && klass <= Data
          data_types[class_name] = klass
        else
          raise ConfigurationError,
                "JsonSerializer types must be named Data.define classes or implement #as_json and .from_h"
        end
      end

      def custom_as_json_defined?(klass)
        return false unless klass.method_defined?(:as_json)

        owner = klass.instance_method(:as_json).owner
        owner != Object && owner != Kernel
      end

      def accepts_keyword?(method_obj, keyword)
        method_obj.parameters.any? do |type, name|
          type == :keyrest || ((type == :key || type == :keyreq) && name == keyword)
        end
      end

      def encode_value(value)
        case value
        when nil, true, false, Integer, Float, String
          value
        when Symbol
          { TYPE_KEY => "Symbol", "value" => value.to_s }
        when Time
          utc = value.getutc
          { TYPE_KEY => "Time", "sec" => utc.to_i, "nsec" => utc.nsec }
        when Array
          value.map { |item| encode_value(item) }
        when Hash
          encode_hash(value)
        else
          encode_object(value)
        end
      end

      def encode_hash(hash)
        if hash.keys.all? { |key| key.is_a?(String) } && !hash.key?(TYPE_KEY)
          hash.transform_values { |entry| encode_value(entry) }
        else
          {
            TYPE_KEY => "Hash",
            "entries" => hash.map { |key, entry| [ encode_value(key), encode_value(entry) ] }
          }
        end
      end

      def encode_object(value)
        class_name = value.class.name
        if !class_name.nil? && custom_types.key?(class_name)
          return encode_custom_object(value, class_name)
        end

        if built_in_instance?(value)
          return value.as_json(encoder: ->(item) { encode_value(item) })
        end

        if value.is_a?(Data) && !class_name.nil? && data_types.key?(class_name)
          # @type var raw_members: Hash[Symbol, untyped]
          raw_members = {}
          value.members.each { |member| raw_members[member] = value.public_send(member) }
          return {
            TYPE_KEY => "Data",
            "class" => class_name,
            "members" => encode_value(raw_members)
          }
        end

        raise CheckpointError,
              "Unsupported value of type #{value.class} in JsonSerializer " \
              "(register custom Data.define or #as_json/.from_h types via types: [...])"
      end

      def built_in_instance?(value)
        BUILT_IN_TYPES.values.any? { |klass| value.instance_of?(klass) }
      end

      def encode_custom_object(value, class_name)
        raw_attrs = if accepts_keyword?(value.method(:as_json), :encoder)
          value.as_json(encoder: ->(item) { encode_value(item) })
        else
          result = value.as_json
          raise CheckpointError, "#{value.class}#as_json must return a Hash" unless result.is_a?(Hash)

          encode_value(result)
        end
        raise CheckpointError, "#{value.class}#as_json must return a Hash" unless raw_attrs.is_a?(Hash)

        { TYPE_KEY => "Object", "class" => class_name, "attributes" => raw_attrs }
      end

      def decode_value(raw)
        case raw
        when nil, true, false, Integer, Float, String
          raw
        when Array
          raw.map { |item| decode_value(item) }
        when Hash
          raw.key?(TYPE_KEY) ? decode_tagged(raw) : raw.transform_values { |entry| decode_value(entry) }
        else
          raise CheckpointError, "Unexpected JSON value of type #{raw.class}"
        end
      end

      def decode_tagged(raw)
        type_name = raw.fetch(TYPE_KEY)
        case type_name
        when "Symbol"
          decode_symbol(raw)
        when "Time"
          decode_time(raw)
        when "Hash"
          decode_tagged_hash(raw.fetch("entries"))
        when "Data"
          decode_custom_data(raw)
        when "Object"
          decode_custom_object(raw)
        else
          decode_built_in(type_name, raw)
        end
      end

      def decode_symbol(raw)
        value = raw.fetch("value")
        raise CheckpointError, "Serialized Symbol value must be a String" unless value.is_a?(String)

        value.to_sym
      end

      def decode_time(raw)
        sec = raw.fetch("sec")
        nsec = raw.fetch("nsec")
        unless sec.is_a?(Integer) && nsec.is_a?(Integer)
          raise CheckpointError, "Serialized Time sec and nsec must be Integers"
        end

        Time.at(sec, nsec, :nanosecond).utc
      end

      def decode_built_in(type_name, raw)
        klass = BUILT_IN_TYPES[type_name]
        raise CheckpointError, "Unknown serialized type '#{type_name}'" if klass.nil?

        klass.from_h(raw, decoder: ->(item) { decode_value(item) })
      end

      def decode_tagged_hash(entries)
        raise CheckpointError, "Serialized Hash entries must be an Array" unless entries.is_a?(Array)

        # @type var result: Hash[untyped, untyped]
        result = {}
        entries.each do |pair|
          raise CheckpointError, "Serialized Hash entry must be a 2-element Array" unless pair.is_a?(Array) && pair.length == 2

          result[decode_value(pair[0])] = decode_value(pair[1])
        end
        result
      end

      def decode_custom_data(raw)
        class_name = raw.fetch("class")
        klass = data_types[class_name]
        raise CheckpointError, "Unregistered Data class '#{class_name}' in checkpoint payload" if klass.nil?

        members = decode_value(raw.fetch("members"))
        raise CheckpointError, "Serialized Data members must be a Hash" unless members.is_a?(Hash)

        # @type var symbolized: Hash[Symbol, untyped]
        symbolized = Collection.symbolize_keys(members)
        klass.public_send(:new, **symbolized)
      end

      def decode_custom_object(raw)
        class_name = raw.fetch("class")
        klass = custom_types[class_name]
        raise CheckpointError, "Unregistered Object class '#{class_name}' in checkpoint payload" if klass.nil?

        attrs = raw.fetch("attributes")
        raise CheckpointError, "Serialized Object attributes must be a Hash" unless attrs.is_a?(Hash)

        if accepts_keyword?(klass.method(:from_h), :decoder)
          klass.from_h(attrs, decoder: ->(item) { decode_value(item) })
        else
          klass.from_h(decode_value(attrs))
        end
      end
    end
  end
end
