module StateGraph
  module Adapters
    # Base capability codec for provider token usage normalization.
    # Doubles as a Null Object when an adapter does not define its own ::Usage subclass.
    class Usage
      def initialize(adapter:)
        @adapter = adapter
        freeze
      end

      def decode(raw_response, request:)
        coerce_usage(decode_usage(raw_response, request: request))
      end

      private

      attr_reader :adapter

      def decode_usage(_raw_response, request:)
        nil
      end

      def coerce_usage(value)
        case value
        when nil
          StateGraph::Usage.new
        when StateGraph::Usage
          value
        when Hash
          attrs = StateGraph::Collection.symbolize_keys(value)
          StateGraph::Usage.new(
            input_tokens: attrs[:input_tokens].to_i,
            output_tokens: attrs[:output_tokens].to_i,
            cache_read_tokens: attrs[:cache_read_tokens].to_i,
            cache_write_tokens: attrs[:cache_write_tokens].to_i
          )
        else
          raise ArgumentError, "Adapter usage decoder must return StateGraph::Usage, Hash, or nil (got #{value.class})"
        end
      end
    end
  end
end
