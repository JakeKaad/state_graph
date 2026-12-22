module StateGraph
  # Conditional router for ReAct loops: routes to tools_node when the latest message
  # is an assistant Message requesting tool calls, otherwise routes to end_node (FINISH).
  class ToolsCondition
    attr_reader :tools_node, :end_node

    def self.call(state, context: nil)
      DEFAULT_INSTANCE.call(state, context: context)
    end

    def initialize(
      tools_node: :tools,
      end_node: StateGraph::FINISH,
      messages_reader: nil
    )
      @tools_node = validate_target!(tools_node, "tools_node")
      @end_node = validate_target!(end_node, "end_node")
      if !messages_reader.nil? && !messages_reader.respond_to?(:call)
        raise ConfigurationError, "messages_reader must respond to #call"
      end

      @messages_reader = messages_reader
      freeze
    end

    def call(state, context: nil)
      last_message = read_last_message(state, context)
      return end_node if last_message.nil?
      raise ConfigurationError, "Latest message must be a StateGraph::Message" unless last_message.is_a?(Message)

      last_message.role == :assistant && last_message.tool_calls? ? tools_node : end_node
    end

    private

    attr_reader :messages_reader

    def read_last_message(state, context)
      if messages_reader
        messages = Callable.call_with_optional_context(messages_reader, state, context)
        raise ConfigurationError, "messages_reader must return an Array" unless messages.is_a?(Array)

        return messages.last
      end

      return state.last_message if state.is_a?(State)

      raise ConfigurationError,
            "ToolsCondition expects a StateGraph::State (got #{state.class}); pass messages_reader: for custom state types"
    end

    def validate_target!(value, field_name)
      return value if value == StateGraph::FINISH
      return value if value.is_a?(Symbol) && !value.to_s.strip.empty?
      return value.dup.freeze if value.is_a?(String) && !value.strip.empty?

      raise ConfigurationError, "#{field_name} must be a non-empty Symbol, String, or StateGraph::FINISH"
    end

    DEFAULT_INSTANCE = new
  end
end
