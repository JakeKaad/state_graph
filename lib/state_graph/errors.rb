module StateGraph
  # Base error class for all StateGraph failures.
  class Error < StandardError; end

  # Raised when graph wiring, node contracts, or schema definitions are invalid.
  class ConfigurationError < Error; end

  # Raised when a tool call references a tool not registered in ToolNode.
  class UnknownToolError < Error
    attr_reader :tool_name, :tool_call_id

    def initialize(message = nil, tool_name:, tool_call_id: nil)
      @tool_name = tool_name.to_s
      @tool_call_id = tool_call_id&.to_s
      super(message || "Unknown tool '#{@tool_name}'")
    end
  end

  # Shared trace aggregation helpers for results and errors carrying a TraceStep list.
  module TraceTelemetry
    def total_duration_ms
      trace.sum(&:duration_ms)
    end

    def total_usage
      trace.reduce(Usage.new) do |acc, step|
        step_usage = step.metadata[:usage]
        step_usage.is_a?(Usage) ? acc + step_usage : acc
      end
    end

    def thinking
      trace.each_with_object(Array.new) do |step, collected|
        entry = step.metadata[:thinking]
        case entry
        when Thinking
          collected << entry
        when Array
          entry.each { |item| collected << item if item.is_a?(Thinking) }
        end
      end.freeze
    end
  end

  # Raised when graph traversal exceeds the configured max_steps budget.
  class MaxStepsExceededError < Error
    include TraceTelemetry

    attr_reader :max_steps, :trace

    def initialize(message = nil, max_steps:, trace:)
      @max_steps = max_steps
      @trace = trace.dup.freeze
      super(message || "Graph execution exceeded max_steps (#{max_steps})")
    end
  end

  # Raised by Runner when a node fails; carries the last good state and trace.
  # The original exception is available via #cause.
  class NodeExecutionError < Error
    include TraceTelemetry

    attr_reader :node_name, :step_number, :state, :trace

    def initialize(message = nil, node_name:, step_number:, state:, trace:)
      @node_name = node_name
      @step_number = step_number
      @state = state
      @trace = trace.dup.freeze
      super(message || "Node #{node_name.inspect} failed at step #{step_number}")
    end
  end

  # Raised by Runner when evaluating an outgoing edge fails after a node completes.
  # Preserves the post-node state, completed node TraceStep (with usage), and original #cause.
  class RoutingError < Error
    include TraceTelemetry

    attr_reader :node_name, :step_number, :state, :trace

    def initialize(message = nil, node_name:, step_number:, state:, trace:)
      @node_name = node_name
      @step_number = step_number
      @state = state
      @trace = trace.dup.freeze
      super(message || "Edge from #{node_name.inspect} failed at step #{step_number}")
    end
  end

  # Raised by LLM transport adapters when a provider request fails.
  class AdapterError < Error
    attr_reader :cause_error, :retryable, :status_code, :usage, :attempts

    def initialize(message = nil, cause_error: nil, usage: nil, retryable: false, status_code: nil, attempts: nil)
      @cause_error = cause_error
      @usage = usage
      @retryable = !!retryable
      @status_code = status_code
      @attempts = attempts&.to_i
      super(message || cause_error&.message || "LLM adapter request failed")
    end

    def retryable?
      retryable
    end

    def with_context(usage: self.usage, attempts: self.attempts)
      self.class.new(
        message,
        cause_error: cause_error,
        usage: usage,
        retryable: retryable?,
        status_code: status_code,
        attempts: attempts
      )
    end
  end

  # Raised when raw model output cannot be parsed or fails schema validation.
  class SchemaValidationError < Error
    attr_reader :raw_payload, :validation_error

    def initialize(message = nil, raw_payload: nil, validation_error: nil)
      @raw_payload = raw_payload
      @validation_error = validation_error
      super(message || validation_error&.message || "Schema validation failed")
    end
  end

  # Raised when StructuredNode exhausts all validation retry attempts.
  class ValidationExhaustedError < Error
    attr_reader :attempts, :last_error, :usage, :model, :provider, :finish_reason, :raw_content, :duration_ms

    def initialize(
      message = nil,
      attempts:,
      last_error:,
      usage:,
      model: nil,
      provider: nil,
      finish_reason: nil,
      raw_content: nil,
      duration_ms: 0
    )
      @attempts = attempts
      @last_error = last_error
      @usage = usage
      @model = model&.to_s
      @provider = provider&.to_s
      @finish_reason = finish_reason&.to_sym
      @raw_content = raw_content
      @duration_ms = duration_ms.to_i
      super(message || "Schema validation failed after #{attempts} attempts: #{last_error&.message}")
    end
  end
end
