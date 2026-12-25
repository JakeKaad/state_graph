module StateGraph
  # @api private
  # Recursive plain-JSON encoding/decoding fallback for built-in value objects
  # when #as_json / .from_h are invoked without a Checkpointers::JsonSerializer codec.
  module JsonCodec
    TYPE_KEY = "__sg_type__".freeze

    class << self
      def encode(value)
        case value
        when Array
          value.map { |item| encode(item) }
        when Hash
          # @type var out: Hash[String, untyped]
          out = {}
          value.each { |key, entry| out[key.to_s] = encode(entry) }
          out
        else
          value.respond_to?(:as_json) ? value.as_json : value
        end
      end

      def decode(value)
        case value
        when Array
          value.map { |item| decode(item) }
        when Hash
          decode_hash(value)
        else
          value
        end
      end

      private

      def decode_hash(hash)
        type_name = hash[TYPE_KEY]
        if type_name.is_a?(String)
          klass = built_in_types[type_name]
          return klass.from_h(hash) unless klass.nil?
        end

        hash.transform_values { |entry| decode(entry) }
      end

      def built_in_types
        {
          "State" => StateGraph::State,
          "Prompt" => StateGraph::Prompt,
          "Message" => StateGraph::Message,
          "ToolCall" => StateGraph::ToolCall,
          "Thinking" => StateGraph::Thinking,
          "Usage" => StateGraph::Usage,
          "Send" => StateGraph::Send
        }
      end
    end
  end
end
