module StateGraph
  module Adapters
    class RubyLLM < Base
      # RubyLLM tool definition and call codec preserving provider_call_id, thought signatures,
      # and malformed argument diagnostics across multi-turn replays.
      class Tools < Adapters::Tools
        BRIDGE_MUTEX = Mutex.new
        private_constant :BRIDGE_MUTEX

        # Duck-typed tool definition matching RubyLLM::Chat#with_tools and protocol serializers.
        ToolDefinitionBridge = Data.define(:name, :description, :parameters_schema)

        class ToolDefinitionBridge
          def qualified_name
            name
          end

          def namespace
            nil
          end

          def declared_parameters
            {}
          end

          def provider_options
            {}
          end

          def deferred?
            false
          end

          def background?
            false
          end

          def exclusive?
            false
          end

          def requires_approval?(_tool_call = nil)
            false
          end
        end
        private_constant :ToolDefinitionBridge

        private

        def encode_tool_definitions(tools, tool_choice:, target:, request:)
          if tools.any?
            bridged = tools.map { |tool| build_bridged_tool(tool) }
            target.with_tools(*bridged)
          end

          target.with_tool_options(choice: tool_choice) unless tool_choice.nil?
          target
        end

        def build_bridged_tool(tool)
          klass = resolve_bridge_class
          klass.new(
            name: tool.name,
            description: tool.description,
            parameters_schema: tool.parameters
          )
        end

        def resolve_bridge_class
          return ToolDefinitionBridge unless Object.const_defined?(:RubyLLM)

          # @type var ruby_llm: untyped
          ruby_llm = Object.const_get(:RubyLLM)
          return ToolDefinitionBridge unless ruby_llm.const_defined?(:Tool)

          BRIDGE_MUTEX.synchronize do
            cached = self.class.instance_variable_get(:@ruby_llm_bridge_class)
            return cached unless cached.nil?

            bridge_class = build_ruby_llm_bridge_class(ruby_llm.const_get(:Tool))
            self.class.instance_variable_set(:@ruby_llm_bridge_class, bridge_class)
            bridge_class
          end
        end

        def build_ruby_llm_bridge_class(base_tool)
          bridge_class = Class.new(base_tool)
          bridge_class.attr_reader(:name, :description, :parameters_schema)
          bridge_class.define_method(:initialize) do |name:, description:, parameters_schema:|
            @name = name
            @description = description
            @parameters_schema = parameters_schema
          end
          bridge_class.define_method(:background?) { false } unless bridge_class.method_defined?(:background?)
          bridge_class
        end

        def encode_tool_calls(tool_calls, target:, request:)
          target[:tool_calls] = format_outgoing_tool_calls(tool_calls)
          target
        end

        def decode_tool_calls(raw_message, request:)
          return [] unless raw_message.respond_to?(:tool_calls)

          raw_calls = raw_message.tool_calls
          return [] if raw_calls.nil?

          items = raw_calls.is_a?(Hash) ? raw_calls.values : raw_calls.to_a
          items.map { |call| normalize_tool_call(call) }
        end

        def format_outgoing_tool_calls(tool_calls)
          # @type var formatted: Hash[String, Hash[Symbol, untyped]]
          formatted = {}
          tool_calls.each do |call|
            signature = call.metadata[:thought_signature]
            provider_call_id = call.metadata[:provider_call_id]
            formatted[call.id] = {
              id: call.id,
              provider_call_id: provider_call_id,
              name: call.name,
              arguments: call.arguments,
              thought_signature: signature
            }.compact
          end
          formatted
        end

        def normalize_tool_call(call)
          if call.is_a?(Hash)
            attrs = StateGraph::Collection.symbolize_keys(call)
            # @type var metadata: Hash[Symbol, untyped]
            metadata = {}
            provider_call_id = assign_provider_call_id!(metadata, attrs[:provider_call_id])
            metadata[:thought_signature] = attrs[:thought_signature] unless attrs[:thought_signature].nil?
            if attrs.key?(:malformed_arguments) && !attrs[:malformed_arguments].nil?
              metadata[:malformed_arguments] = attrs[:malformed_arguments]
            end
            return StateGraph::ToolCall.new(
              id: attrs[:id] || provider_call_id,
              name: attrs[:name],
              arguments: attrs[:arguments] || {},
              metadata: metadata
            )
          end

          # @type var metadata: Hash[Symbol, untyped]
          metadata = {}
          raw_provider_call_id = call.respond_to?(:provider_call_id) ? call.provider_call_id : nil
          provider_call_id = assign_provider_call_id!(metadata, raw_provider_call_id)
          sig = call.respond_to?(:thought_signature) ? call.thought_signature : nil
          metadata[:thought_signature] = sig unless sig.nil?
          if call.respond_to?(:malformed_arguments?) && call.malformed_arguments?
            metadata[:malformed_arguments] = call.malformed_arguments
          end
          StateGraph::ToolCall.new(
            id: call.id || provider_call_id,
            name: call.name,
            arguments: call.arguments || {},
            metadata: metadata
          )
        end

        def assign_provider_call_id!(metadata, value)
          return nil if value.nil?

          text = value.to_s.strip
          return nil if text.empty?

          metadata[:provider_call_id] = text
          text
        end
      end
    end
  end
end
