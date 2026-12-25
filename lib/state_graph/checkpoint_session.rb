module StateGraph
  # @api private
  # Coordinates checkpoint validation, starting-point resolution, history queries, and per-step persistence.
  class CheckpointSession
    UNSET = Object.new.freeze
    private_constant :UNSET

    REQUIRED_METHODS = %i[save latest fetch history].freeze

    def initialize(graph:, checkpointer: nil)
      validate_checkpointer!(checkpointer)
      @graph = graph
      @checkpointer = checkpointer
      @accepts_expected_parent_id = compute_accepts_expected_parent_id(checkpointer)
      freeze
    end

    def history(thread_id:, limit: nil)
      raise ConfigurationError, "Runner has no checkpointer configured" if checkpointer.nil?

      normalized_thread_id = validate_thread_id!(thread_id)
      validate_history_limit!(limit)
      checkpointer.history(thread_id: normalized_thread_id, limit: limit)
    rescue ConfigurationError, CheckpointError
      raise
    rescue StandardError => e
      raise CheckpointError.new("Checkpointer history failed: #{e.message}", thread_id: thread_id, cause_error: e)
    end

    def validate_call_options!(thread_id:, checkpoint_id:)
      raise ConfigurationError, "checkpoint_id requires thread_id" if !checkpoint_id.nil? && thread_id.nil?
      raise ConfigurationError, "thread_id requires a checkpointer" if !thread_id.nil? && checkpointer.nil?

      normalized_thread_id = thread_id.nil? ? nil : validate_thread_id!(thread_id)
      normalized_checkpoint_id = checkpoint_id.nil? ? nil : validate_checkpoint_id!(checkpoint_id)
      [ normalized_thread_id, normalized_checkpoint_id ]
    end

    def validate_resume_options!(thread_id:, checkpoint_id:)
      raise ConfigurationError, "Runner#resume requires a checkpointer" if checkpointer.nil?

      normalized_thread_id = validate_thread_id!(thread_id)
      normalized_checkpoint_id = checkpoint_id.nil? ? nil : validate_checkpoint_id!(checkpoint_id)
      [ normalized_thread_id, normalized_checkpoint_id ]
    end

    def resolve_resume(thread_id:, checkpoint_id:)
      latest = fetch_latest_checkpoint(thread_id)
      if latest.nil?
        raise CheckpointNotFoundError.new(thread_id: thread_id, checkpoint_id: checkpoint_id) unless checkpoint_id.nil?

        raise CheckpointError.new("Cannot resume thread '#{thread_id}': no checkpoints exist", thread_id: thread_id)
      end

      if !checkpoint_id.nil? && latest.checkpoint_id != checkpoint_id
        existing = fetch_checkpoint(thread_id, checkpoint_id)
        raise CheckpointNotFoundError.new(thread_id: thread_id, checkpoint_id: checkpoint_id) if existing.nil?

        raise CheckpointConflictError.new(
          "Stale resume on thread '#{thread_id}': expected head checkpoint '#{checkpoint_id}', got '#{latest.checkpoint_id}'",
          thread_id: thread_id,
          checkpoint_id: checkpoint_id,
          state: latest.state
        )
      end

      unless latest.interrupted?
        raise CheckpointError.new(
          "Cannot resume thread '#{thread_id}': latest checkpoint '#{latest.checkpoint_id}' is not interrupted",
          thread_id: thread_id,
          checkpoint_id: latest.checkpoint_id,
          state: latest.state
        )
      end

      validate_resume_node!(latest.next_node, thread_id: thread_id, checkpoint_id: latest.checkpoint_id, state: latest.state)
      [ latest.state, latest.next_node, latest.checkpoint_id, latest.interrupt_payload, latest.interrupt_frame, true ]
    end

    def resolve_start(initial_state:, thread_id:, checkpoint_id:)
      if thread_id.nil?
        raise ConfigurationError, "initial_state is required when thread_id is not provided" if initial_state.equal?(UNSET)

        return [ initial_state, graph.entry.node_name, nil, false ]
      end

      unless checkpoint_id.nil?
        return resolve_fork_point(initial_state: initial_state, thread_id: thread_id, checkpoint_id: checkpoint_id)
      end

      resolve_thread_point(initial_state: initial_state, thread_id: thread_id)
    end

    def record_step(
      thread_id:,
      parent_id:,
      node_name:,
      next_node:,
      state:,
      trace_step:,
      step_number:,
      trace:,
      enforce_head_cas: true
    )
      return parent_id if checkpointer.nil? || thread_id.nil?

      checkpoint = Checkpoint.new(
        thread_id: thread_id,
        parent_id: parent_id,
        node_name: node_name,
        next_node: next_node,
        state: state,
        metadata: trace_step.metadata.merge(step_number: step_number),
        interrupted: false
      )
      persist_checkpoint(
        checkpoint,
        parent_id: parent_id,
        enforce_head_cas: enforce_head_cas,
        state: state,
        trace: trace
      ).checkpoint_id
    end

    def record_interrupt(
      thread_id:,
      parent_id:,
      node_name:,
      state:,
      payload:,
      trace_step:,
      step_number:,
      trace:,
      frame: nil,
      enforce_head_cas: true
    )
      return parent_id if checkpointer.nil? || thread_id.nil?

      # @type var base_meta: Hash[Symbol | String, untyped]
      base_meta = trace_step ? trace_step.metadata.except(:interrupt_payload) : {}
      checkpoint = Checkpoint.new(
        thread_id: thread_id,
        parent_id: parent_id,
        node_name: node_name,
        next_node: node_name,
        state: state,
        metadata: base_meta.merge(step_number: step_number),
        interrupted: true,
        interrupt_payload: payload,
        interrupt_frame: frame
      )
      persist_checkpoint(
        checkpoint,
        parent_id: parent_id,
        enforce_head_cas: enforce_head_cas,
        state: state,
        trace: trace
      ).checkpoint_id
    end

    private

    attr_reader :graph, :checkpointer, :accepts_expected_parent_id

    def validate_checkpointer!(checkpointer)
      return if checkpointer.nil?

      missing = REQUIRED_METHODS.reject { |method_name| checkpointer.respond_to?(method_name) }
      return if missing.empty?

      raise ConfigurationError, "checkpointer is missing required methods: #{missing.join(', ')}"
    end

    def validate_thread_id!(thread_id)
      unless thread_id.is_a?(String) && !thread_id.strip.empty?
        raise ConfigurationError, "thread_id must be a non-blank String"
      end

      thread_id.frozen? ? thread_id : thread_id.dup.freeze
    end

    def validate_checkpoint_id!(checkpoint_id)
      unless checkpoint_id.is_a?(String) && !checkpoint_id.strip.empty?
        raise ConfigurationError, "checkpoint_id must be a non-blank String"
      end

      checkpoint_id.frozen? ? checkpoint_id : checkpoint_id.dup.freeze
    end

    def validate_history_limit!(limit)
      return if limit.nil? || (limit.is_a?(Integer) && limit.positive?)

      raise ConfigurationError, "limit must be a positive Integer or nil"
    end

    def resolve_fork_point(initial_state:, thread_id:, checkpoint_id:)
      base = fetch_checkpoint(thread_id, checkpoint_id)
      raise CheckpointNotFoundError.new(thread_id: thread_id, checkpoint_id: checkpoint_id) if base.nil?

      if base.finished?
        return [ base.state, Graph::FINISH, base.checkpoint_id, false ] if initial_state.equal?(UNSET)

        return [ initial_state, graph.entry.node_name, base.checkpoint_id, false ]
      end

      if base.interrupted? && initial_state.equal?(UNSET)
        raise CheckpointError.new(
          "Checkpoint '#{base.checkpoint_id}' on thread '#{thread_id}' is interrupted; " \
          "call Runner#resume(thread_id:, input:) to continue, or pass initial_state to fork",
          thread_id: thread_id,
          checkpoint_id: base.checkpoint_id,
          state: base.state
        )
      end

      resolved_state = initial_state.equal?(UNSET) ? base.state : initial_state
      validate_resume_node!(base.next_node, thread_id: thread_id, checkpoint_id: base.checkpoint_id, state: resolved_state)
      [ resolved_state, base.next_node, base.checkpoint_id, false ]
    end

    def resolve_thread_point(initial_state:, thread_id:)
      latest = fetch_latest_checkpoint(thread_id)
      if latest.nil?
        raise ConfigurationError, "initial_state is required when starting a new thread '#{thread_id}'" if initial_state.equal?(UNSET)

        return [ initial_state, graph.entry.node_name, nil, true ]
      end

      if latest.finished?
        return [ latest.state, Graph::FINISH, latest.checkpoint_id, true ] if initial_state.equal?(UNSET)

        return [ initial_state, graph.entry.node_name, latest.checkpoint_id, true ]
      end

      if latest.interrupted?
        raise CheckpointError.new(
          "Thread '#{thread_id}' is interrupted at checkpoint '#{latest.checkpoint_id}'; " \
          "call Runner#resume(thread_id:, input:) to continue (or pass checkpoint_id: with initial_state to fork)",
          thread_id: thread_id,
          checkpoint_id: latest.checkpoint_id,
          state: latest.state
        )
      end

      unless initial_state.equal?(UNSET)
        raise ConfigurationError,
              "Cannot pass initial_state when resuming unfinished thread '#{thread_id}' " \
              "(omit initial_state to resume, or pass checkpoint_id: to fork)"
      end

      validate_resume_node!(latest.next_node, thread_id: thread_id, checkpoint_id: latest.checkpoint_id, state: latest.state)
      [ latest.state, latest.next_node, latest.checkpoint_id, true ]
    end

    def validate_resume_node!(node_name, thread_id:, checkpoint_id:, state:)
      return if node_name == Graph::FINISH || graph.nodes.key?(node_name)

      raise CheckpointError.new(
        "Cannot resume from checkpoint '#{checkpoint_id}' on thread '#{thread_id}': " \
        "unknown node #{node_name.inspect}",
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        state: state
      )
    end

    def fetch_checkpoint(thread_id, checkpoint_id)
      checkpointer.fetch(thread_id: thread_id, checkpoint_id: checkpoint_id)
    rescue ConfigurationError, CheckpointError
      raise
    rescue StandardError => e
      raise CheckpointError.new(
        "Checkpointer fetch failed: #{e.message}",
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        cause_error: e
      )
    end

    def fetch_latest_checkpoint(thread_id)
      checkpointer.latest(thread_id: thread_id)
    rescue ConfigurationError, CheckpointError
      raise
    rescue StandardError => e
      raise CheckpointError.new(
        "Checkpointer latest failed: #{e.message}",
        thread_id: thread_id,
        cause_error: e
      )
    end

    def persist_checkpoint(checkpoint, parent_id:, enforce_head_cas:, state:, trace:)
      if enforce_head_cas && accepts_expected_parent_id
        checkpointer.public_send(:save, checkpoint, expected_parent_id: parent_id)
      else
        checkpointer.save(checkpoint)
      end
    rescue ConfigurationError
      raise
    rescue CheckpointError => e
      enriched = e.with_context(state: state, trace: trace)
      raise enriched, enriched.message, e.backtrace, cause: e.cause_error || e.cause
    rescue StandardError => e
      raise CheckpointError.new(
        "Checkpointer save failed: #{e.message}",
        thread_id: checkpoint.thread_id,
        checkpoint_id: checkpoint.checkpoint_id,
        state: state,
        trace: trace,
        cause_error: e
      )
    end

    def compute_accepts_expected_parent_id(checkpointer)
      return false if checkpointer.nil?

      checkpointer.method(:save).parameters.any? do |type, name|
        type == :keyrest || ((type == :key || type == :keyreq) && name == :expected_parent_id)
      end
    end
  end
end
