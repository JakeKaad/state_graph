module StateGraph
  # Raised when a tool call references a tool not registered in ToolNode.
  class UnknownToolError < Error
    attr_reader :tool_name, :tool_call_id

    def initialize(message = nil, tool_name:, tool_call_id: nil)
      @tool_name = tool_name.to_s
      @tool_call_id = tool_call_id&.to_s
      super(message || "Unknown tool '#{@tool_name}'")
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

  # Raised when parallel fan-in reduction or conflict resolution fails.
  # Preserves completed branch trace/usage telemetry and the triggering Conflict (when applicable).
  class ReducerError < Error
    include TraceTelemetry

    attr_reader :step_number, :state, :trace, :conflict

    def initialize(message = nil, step_number: nil, state: nil, trace: [], conflict: nil)
      @step_number = step_number
      @state = state
      @trace = trace.dup.freeze
      @conflict = conflict
      super(message || "Parallel fan-in failed")
    end
  end
end
