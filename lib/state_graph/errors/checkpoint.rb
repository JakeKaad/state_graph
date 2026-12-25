module StateGraph
  # Raised when checkpointer persistence, lookup, serialization, or resume validation fails.
  class CheckpointError < Error
    include TraceTelemetry

    attr_reader :thread_id, :checkpoint_id, :state, :trace, :cause_error

    def initialize(message = nil, thread_id: nil, checkpoint_id: nil, state: nil, trace: [], cause_error: nil)
      @thread_id = thread_id&.to_s
      @checkpoint_id = checkpoint_id&.to_s
      @state = state
      @trace = trace.dup.freeze
      @cause_error = cause_error
      super(message || cause_error&.message || "Checkpoint operation failed")
    end

    def with_context(state: self.state, trace: self.trace)
      enriched = self.class.new(
        message,
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        state: state,
        trace: trace,
        cause_error: cause_error || cause
      )
      enriched.set_backtrace(backtrace) if backtrace
      enriched
    end
  end

  # Raised when a requested checkpoint_id cannot be found for the given thread_id.
  class CheckpointNotFoundError < CheckpointError
    def initialize(message = nil, thread_id: nil, checkpoint_id: nil, state: nil, trace: [], cause_error: nil)
      default_message = "Checkpoint '#{checkpoint_id}' not found for thread '#{thread_id}'"
      super(
        message || default_message,
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        state: state,
        trace: trace,
        cause_error: cause_error
      )
    end
  end

  # Raised on optimistic concurrency conflicts when a thread's head checkpoint has already advanced
  # (during a linear save or a stale Runner#resume).
  class CheckpointConflictError < CheckpointError
    def initialize(message = nil, thread_id: nil, checkpoint_id: nil, state: nil, trace: [], cause_error: nil)
      default_message = "Concurrent checkpoint conflict on thread '#{thread_id}'"
      super(
        message || default_message,
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        state: state,
        trace: trace,
        cause_error: cause_error
      )
    end
  end
end
