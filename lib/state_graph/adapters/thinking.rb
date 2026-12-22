module StateGraph
  module Adapters
    # Base capability codec for reasoning/thinking metadata.
    # Doubles as a Null Object when an adapter does not define its own ::Thinking subclass.
    class Thinking
      def initialize(adapter:)
        @adapter = adapter
        freeze
      end

      def encode(thinking, target:, request:, context: nil)
        return target if thinking.nil?

        encode_thinking(thinking, target: target, request: request, context: context)
      end

      def decode(raw_response, request:, tool_calls: [])
        StateGraph::Thinking.coerce(
          decode_thinking(raw_response, request: request, tool_calls: tool_calls)
        )
      end

      private

      attr_reader :adapter

      def encode_thinking(_thinking, target:, request:, context:)
        target
      end

      def decode_thinking(_raw_response, request:, tool_calls:)
        nil
      end
    end
  end
end
