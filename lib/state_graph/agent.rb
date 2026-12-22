module StateGraph
  # Reusable, immutable ReAct agent node that executes a single LLM turn and appends
  # the assistant response (including tool_calls and thinking) to StateGraph::State.
  class Agent
    attr_reader :model, :tools, :tool_choice, :temperature, :max_output_tokens, :cache

    def initialize(
      adapter:,
      model:,
      tools: [],
      system_instructions: [],
      tool_choice: nil,
      temperature: nil,
      max_output_tokens: nil,
      cache: false,
      messages_reader: nil,
      state_updater: nil
    )
      validate_dependencies!(
        adapter: adapter,
        model: model,
        system_instructions: system_instructions,
        max_output_tokens: max_output_tokens,
        messages_reader: messages_reader,
        state_updater: state_updater
      )

      @adapter = adapter
      @model = model.respond_to?(:call) ? model : model.to_s.strip
      @tools = Request.normalize_tools!(tools)
      @system_instructions = normalize_system_instructions_config(system_instructions)
      @tool_choice = Request.normalize_tool_choice!(tool_choice, @tools)
      @temperature = temperature
      @max_output_tokens = max_output_tokens
      @cache = !!cache
      @messages_reader = messages_reader
      @state_updater = state_updater
      freeze
    end

    def call(state, context: nil)
      validate_state_contract!(state)
      messages = read_messages(state, context)
      resolved_model = resolve_model(state, context)
      resolved_instructions = resolve_instructions(state, context)
      request = Request.new(
        model: resolved_model,
        system_instructions: resolved_instructions,
        messages: messages,
        tools: tools,
        tool_choice: tool_choice,
        cache: cache,
        temperature: temperature,
        max_output_tokens: max_output_tokens,
        metadata: context&.metadata || {}
      )
      response = adapter.complete(request)
      next_state = update_state(state, response)
      StepOutput.new(state: next_state, metadata: build_metadata(response, resolved_model))
    end

    private

    attr_reader :adapter, :system_instructions, :messages_reader, :state_updater

    def validate_dependencies!(adapter:, model:, system_instructions:, max_output_tokens:, messages_reader:, state_updater:)
      raise ConfigurationError, "adapter must respond to #complete" unless adapter.respond_to?(:complete)
      if !model.respond_to?(:call) && model.to_s.strip.empty?
        raise ConfigurationError, "model must not be blank"
      end
      validate_system_instructions!(system_instructions)
      if !max_output_tokens.nil? && !(max_output_tokens.is_a?(Integer) && max_output_tokens.positive?)
        raise ConfigurationError, "max_output_tokens must be a positive Integer"
      end
      validate_optional_callable!(messages_reader, "messages_reader")
      validate_optional_callable!(state_updater, "state_updater")
    end

    def validate_system_instructions!(value)
      return if value.respond_to?(:call) || value.is_a?(String)
      return if value.is_a?(Array) && value.all?(String)

      raise ConfigurationError, "system_instructions must be a String, Array of Strings, or #call"
    end

    def validate_optional_callable!(callable, field_name)
      return if callable.nil? || callable.respond_to?(:call)

      raise ConfigurationError, "#{field_name} must respond to #call"
    end

    def normalize_system_instructions_config(value)
      return value if value.respond_to?(:call)

      Collection.wrap(value).map(&:to_s).freeze
    end

    def validate_state_contract!(state)
      return if state.is_a?(State)
      return if messages_reader && state_updater

      raise ConfigurationError,
            "Agent expects a StateGraph::State (got #{state.class}); pass messages_reader: and state_updater: for custom state types"
    end

    def read_messages(state, context)
      if messages_reader
        messages = Callable.call_with_optional_context(messages_reader, state, context)
        raise ConfigurationError, "messages_reader must return an Array" unless messages.is_a?(Array)

        return messages
      end

      return state.messages if state.is_a?(State)

      raise ConfigurationError,
            "Agent expects a StateGraph::State (got #{state.class}); pass messages_reader: and state_updater: for custom state types"
    end

    def update_state(state, response)
      return state_updater.call(state, response) if state_updater
      return state.append_messages(response.to_message) if state.is_a?(State)

      raise ConfigurationError,
            "Agent expects a StateGraph::State (got #{state.class}); pass messages_reader: and state_updater: for custom state types"
    end

    def resolve_model(state, context)
      resolved = model.respond_to?(:call) ? Callable.call_with_optional_context(model, state, context) : model
      text = resolved.to_s.strip
      raise ConfigurationError, "resolved model must not be blank" if text.empty?

      text
    end

    def resolve_instructions(state, context)
      return system_instructions unless system_instructions.respond_to?(:call)

      resolved = Callable.call_with_optional_context(system_instructions, state, context)
      Collection.wrap(resolved).map(&:to_s).freeze
    end

    def build_metadata(response, resolved_model)
      # @type var metadata: Hash[Symbol, untyped]
      metadata = {
        model: response.model || resolved_model,
        provider: response.provider,
        finish_reason: response.finish_reason,
        usage: response.usage,
        duration_ms: response.duration_ms
      }
      metadata[:thinking] = response.thinking unless response.thinking.nil?
      metadata
    end
  end
end
