module StateGraph
  module Adapters
    # Base capability codec for tool definitions, outgoing tool calls, and incoming tool calls.
    # Doubles as a Null Object when an adapter does not define its own ::Tools subclass.
    class Tools
      def initialize(adapter:)
        @adapter = adapter
        freeze
      end

      def encode_definitions(tools, tool_choice:, target:, request:)
        return target if tools.empty? && tool_choice.nil?

        encode_tool_definitions(tools, tool_choice: tool_choice, target: target, request: request)
      end

      def encode_calls(tool_calls, target:, request:)
        return target if tool_calls.empty?

        encode_tool_calls(tool_calls, target: target, request: request)
      end

      def decode_calls(raw_response, request:)
        raw_calls = decode_tool_calls(raw_response, request: request)
        if raw_calls.nil?
          # @type var empty: Array[StateGraph::ToolCall]
          empty = []
          return empty.freeze
        end

        StateGraph::ToolCall.normalize_list!(raw_calls)
      end

      private

      attr_reader :adapter

      def encode_tool_definitions(_tools, tool_choice:, target:, request:)
        target
      end

      def encode_tool_calls(_tool_calls, target:, request:)
        target
      end

      def decode_tool_calls(_raw_response, request:)
        []
      end
    end
  end
end
