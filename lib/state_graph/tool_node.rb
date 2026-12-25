require "json"

module StateGraph
  # Reusable graph node that executes tool calls from the latest assistant Message
  # strictly in provider order and appends :tool Message results to state.
  class ToolNode
    DEFAULT_ERROR_FORMATTER = lambda do |error, tool_call|
      JSON.generate(
        {
          error: error.message,
          error_type: error.class.name,
          tool: tool_call.name
        }
      )
    end

    def initialize(
      tools:,
      messages_reader: nil,
      state_updater: nil,
      handle_tool_errors: true,
      error_formatter: DEFAULT_ERROR_FORMATTER
    )
      @registry = build_registry!(tools)
      @messages_reader = validate_optional_callable!(messages_reader, "messages_reader")
      @state_updater = validate_optional_callable!(state_updater, "state_updater")
      @error_matcher = normalize_error_matcher!(handle_tool_errors)
      @error_formatter = validate_callable!(error_formatter, "error_formatter")
      freeze
    end

    def call(state, context: nil)
      validate_state_contract!(state)
      messages = read_messages(state, context)
      last_message = messages.last
      return noop_output(state) if last_message.nil?
      raise ConfigurationError, "Latest message must be a StateGraph::Message" unless last_message.is_a?(Message)
      return noop_output(state) unless last_message.role == :assistant && last_message.tool_calls?

      execute_tool_calls(state, last_message.tool_calls, context)
    end

    private

    attr_reader :registry, :messages_reader, :state_updater, :error_matcher, :error_formatter

    def validate_state_contract!(state)
      return if state.is_a?(State)
      return if messages_reader && state_updater

      raise ConfigurationError,
            "ToolNode expects a StateGraph::State (got #{state.class}); pass messages_reader: and state_updater: for custom state types"
    end

    def read_messages(state, context)
      if messages_reader
        messages = Callable.call_with_optional_context(messages_reader, state, context)
        raise ConfigurationError, "messages_reader must return an Array" unless messages.is_a?(Array)

        return messages
      end

      return state.messages if state.is_a?(State)

      raise ConfigurationError,
            "ToolNode expects a StateGraph::State (got #{state.class}); pass messages_reader: and state_updater: for custom state types"
    end

    def update_state(state, tool_messages)
      return state_updater.call(state, tool_messages) if state_updater
      return state.append_messages(tool_messages) if state.is_a?(State)

      raise ConfigurationError,
            "ToolNode expects a StateGraph::State (got #{state.class}); pass messages_reader: and state_updater: for custom state types"
    end

    def execute_tool_calls(state, tool_calls, context)
      # @type var tool_messages: Array[Message]
      tool_messages = []
      # @type var call_summaries: Array[Hash[Symbol, untyped]]
      call_summaries = []
      error_count = 0

      target_id, cached_by_id = extract_interrupt_progress(context)
      clean_context = context&.resumed? ? context.with(resumed: false, resume_value: nil, interrupt_payload: nil, interrupt_frame: nil) : context
      direct_resume_consumed = false

      tool_calls.each do |tool_call|
        cached = cached_by_id[tool_call.id]
        if cached
          message, summary = cached
          tool_messages << message
          call_summaries << summary
          error_count += 1 if summary[:status].to_sym == :error
          next
        end

        call_context = resolve_tool_call_context(
          tool_call_id: tool_call.id,
          context: context,
          clean_context: clean_context,
          target_id: target_id,
          direct_resume_consumed: direct_resume_consumed
        )
        direct_resume_consumed = true if context&.resumed? && target_id.nil? && !direct_resume_consumed

        begin
          message, summary = execute_single_call(tool_call, call_context)
        rescue InterruptSignal => signal
          raise signal.with_frame(
            tool_call_id: tool_call.id,
            completed_messages: tool_messages.dup,
            completed_summaries: call_summaries.dup
          )
        end

        tool_messages << message
        call_summaries << summary
        error_count += 1 if summary[:status] == :error
      end

      next_state = update_state(state, tool_messages)
      StepOutput.new(
        state: next_state,
        metadata: {
          tool_calls: call_summaries.freeze,
          executed_count: tool_messages.length,
          error_count: error_count
        }
      )
    end

    def extract_interrupt_progress(context)
      # @type var cached: Hash[String, [ Message, Hash[Symbol, untyped] ]]
      cached = {}
      return [ nil, cached ] unless context&.resumed? && context.interrupt_frame.is_a?(Hash)

      frame = context.interrupt_frame
      target_id = frame[:tool_call_id] || frame["tool_call_id"]
      messages = Collection.wrap(frame[:completed_messages] || frame["completed_messages"])
      summaries = Collection.wrap(frame[:completed_summaries] || frame["completed_summaries"])
      messages.each_with_index do |msg, idx|
        next unless msg.is_a?(Message) && msg.tool_call_id
        raw_summary = summaries[idx]
        next unless raw_summary.is_a?(Hash)

        # @type var summary: Hash[Symbol, untyped]
        summary = Collection.symbolize_keys(raw_summary)
        cached[msg.tool_call_id] = [ msg, summary.freeze ]
      end
      [ target_id, cached ]
    end

    def resolve_tool_call_context(tool_call_id:, context:, clean_context:, target_id:, direct_resume_consumed:)
      return context unless context&.resumed?
      return target_id == tool_call_id ? context : clean_context unless target_id.nil?

      direct_resume_consumed ? clean_context : context
    end

    def execute_single_call(tool_call, context)
      started_at = Clock.monotonic_ms
      status = :ok
      content = begin
        ensure_arguments_valid!(tool_call)
        handler = registry[tool_call.name]
        raise UnknownToolError.new(tool_name: tool_call.name, tool_call_id: tool_call.id) unless handler

        result = if handler.is_a?(Tool)
          handler.call(tool_call.arguments, context: context)
        else
          Callable.call_with_optional_context(handler, tool_call.arguments, context)
        end
        serialize_result(result)
      rescue StandardError => e
        raise unless catch_error?(e)

        status = :error
        error_formatter.call(e, tool_call).to_s
      end

      summary = {
        id: tool_call.id,
        name: tool_call.name,
        status: status,
        duration_ms: Clock.elapsed_ms_since(started_at)
      }.freeze
      [ Message.tool(content, tool_call_id: tool_call.id), summary ]
    end

    def ensure_arguments_valid!(tool_call)
      return unless tool_call.metadata.key?(:malformed_arguments)

      raise SchemaValidationError.new(
        "Malformed arguments for tool '#{tool_call.name}'",
        raw_payload: tool_call.metadata[:malformed_arguments]
      )
    end

    def serialize_result(result)
      case result
      when String then result
      when nil then ""
      when Hash, Array then JSON.generate(result)
      else result.to_s
      end
    end

    def catch_error?(error)
      return false if error.is_a?(InterruptSignal)
      return true if error_matcher == true
      return false unless error_matcher.is_a?(Array)

      error_matcher.any? { |klass| error.is_a?(klass) }
    end

    def noop_output(state)
      # @type var empty_calls: Array[Hash[Symbol, untyped]]
      empty_calls = []
      StepOutput.new(
        state: state,
        metadata: {
          tool_calls: empty_calls.freeze,
          executed_count: 0,
          error_count: 0
        }
      )
    end

    def build_registry!(tools)
      # @type var built: Hash[String, untyped]
      built = {}
      case tools
      when Array
        raise ConfigurationError, "tools must be a non-empty Array of StateGraph::Tool or Hash" if tools.empty?

        tools.each { |tool| register_tool_object!(built, tool) }
      when Hash
        raise ConfigurationError, "tools must be a non-empty Array of StateGraph::Tool or Hash" if tools.empty?

        tools.each { |name, handler| register_hash_tool!(built, name, handler) }
      else
        raise ConfigurationError, "tools must be a non-empty Array of StateGraph::Tool or Hash"
      end

      built.freeze
    end

    def register_tool_object!(registry_map, tool)
      raise ConfigurationError, "tools Array entries must be StateGraph::Tool" unless tool.is_a?(Tool)
      raise ConfigurationError, "Tool '#{tool.name}' has no executable handler" unless tool.executable?
      raise ConfigurationError, "Duplicate tool name '#{tool.name}'" if registry_map.key?(tool.name)

      registry_map[tool.name] = tool
    end

    def register_hash_tool!(registry_map, raw_name, handler)
      unless raw_name.is_a?(Symbol) || raw_name.is_a?(String)
        raise ConfigurationError, "Tool name must be a non-blank Symbol or String"
      end

      name = raw_name.to_s.strip
      raise ConfigurationError, "Tool name must be a non-blank Symbol or String" if name.empty?
      raise ConfigurationError, "Duplicate tool name '#{name}'" if registry_map.key?(name)

      if handler.is_a?(Tool)
        if handler.name != name
          raise ConfigurationError, "Tool key '#{name}' does not match Tool#name '#{handler.name}'"
        end
        raise ConfigurationError, "Tool '#{name}' has no executable handler" unless handler.executable?

        registry_map[name] = handler
      elsif handler.respond_to?(:call)
        registry_map[name] = handler
      else
        raise ConfigurationError, "Tool handler for '#{name}' must respond to #call"
      end
    end

    def validate_callable!(callable, field_name)
      return callable if callable.respond_to?(:call)

      raise ConfigurationError, "#{field_name} must respond to #call"
    end

    def validate_optional_callable!(callable, field_name)
      return nil if callable.nil?

      validate_callable!(callable, field_name)
    end

    def normalize_error_matcher!(handle_tool_errors)
      case handle_tool_errors
      when true, false then handle_tool_errors
      when Class
        ensure_standard_error_class!(handle_tool_errors)
        [ handle_tool_errors ].freeze
      when Array
        if handle_tool_errors.empty?
          raise ConfigurationError, "handle_tool_errors Array must be non-empty"
        end

        handle_tool_errors.each { |klass| ensure_standard_error_class!(klass) }
        handle_tool_errors.dup.freeze
      else
        raise ConfigurationError, "handle_tool_errors must be true, false, a StandardError subclass, or an Array of them"
      end
    end

    def ensure_standard_error_class!(klass)
      return if klass.is_a?(Class) && klass <= StandardError

      raise ConfigurationError, "handle_tool_errors entries must be subclasses of StandardError (got #{klass.inspect})"
    end
  end
end
