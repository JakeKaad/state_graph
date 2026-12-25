module StateGraph
  # Executes a StateGraph from its entry node to FINISH while coordinating observers and optional checkpointing.
  class Runner
    UNSET = CheckpointSession.const_get(:UNSET)
    private_constant :UNSET

    REQUIRED_CHECKPOINTER_METHODS = CheckpointSession::REQUIRED_METHODS
    DEFAULT_OBSERVER_ERROR_HANDLER = ObserverDispatcher::DEFAULT_ERROR_HANDLER

    # on_observer_error: #call(error, trace_step); observer failures never abort or mask a run.
    # around_step: #call(context, state) { ... } hooks wrapping node execution.
    # checkpointer: optional Checkpointers::Base or duck-type responding to #save, #latest, #fetch, #history.
    def initialize(
      graph:,
      observers: [],
      on_observer_error: DEFAULT_OBSERVER_ERROR_HANDLER,
      around_step: [],
      checkpointer: nil
    )
      raise ConfigurationError, "graph must be a StateGraph::Graph" unless graph.is_a?(Graph)

      @graph = graph
      @observer_dispatcher = ObserverDispatcher.new(observers: observers, on_error: on_observer_error)
      @step_executor = StepExecutor.new(
        graph: graph,
        observer_dispatcher: @observer_dispatcher,
        around_steps: around_step
      )
      @checkpoint_session = CheckpointSession.new(graph: graph, checkpointer: checkpointer)
      freeze
    end

    # Returns chronological Checkpoint snapshots for thread_id (oldest -> newest).
    def history(thread_id:, limit: nil)
      checkpoint_session.history(thread_id: thread_id, limit: limit)
    end

    # Runs the graph from entry (or resumes/forks when thread_id:/checkpoint_id: are supplied).
    # Omit initial_state to resume a non-interrupted unfinished thread; interrupted threads require #resume.
    def call(initial_state = UNSET, metadata: {}, raise_on_error: true, thread_id: nil, checkpoint_id: nil)
      normalized_thread_id, normalized_checkpoint_id = checkpoint_session.validate_call_options!(
        thread_id: thread_id,
        checkpoint_id: checkpoint_id
      )
      fallback_state = initial_state.equal?(UNSET) ? nil : initial_state

      execute(
        thread_id: normalized_thread_id,
        metadata: metadata,
        raise_on_error: raise_on_error,
        fallback_state: fallback_state
      ) do
        state, current_node, parent_checkpoint_id, enforce_head_cas = checkpoint_session.resolve_start(
          initial_state: initial_state,
          thread_id: normalized_thread_id,
          checkpoint_id: normalized_checkpoint_id
        )
        [ state, current_node, parent_checkpoint_id, enforce_head_cas, false, nil, nil, nil ]
      end
    end

    # Resumes an interrupted thread from its head checkpoint (verifying checkpoint_id: when provided).
    # Replays the interrupted node with Context#resumed? == true, #resume_value, and #interrupt_payload.
    def resume(thread_id:, input: nil, checkpoint_id: nil, metadata: {}, raise_on_error: true)
      normalized_thread_id, normalized_checkpoint_id = checkpoint_session.validate_resume_options!(
        thread_id: thread_id,
        checkpoint_id: checkpoint_id
      )

      execute(
        thread_id: normalized_thread_id,
        metadata: metadata,
        raise_on_error: raise_on_error,
        fallback_state: nil
      ) do
        state, current_node, parent_checkpoint_id, saved_payload, saved_frame, enforce_head_cas = checkpoint_session.resolve_resume(
          thread_id: normalized_thread_id,
          checkpoint_id: normalized_checkpoint_id
        )
        [ state, current_node, parent_checkpoint_id, enforce_head_cas, true, input, saved_payload, saved_frame ]
      end
    end

    private

    attr_reader :graph, :observer_dispatcher, :step_executor, :checkpoint_session

    def execute(thread_id:, metadata:, raise_on_error:, fallback_state:)
      # @type var trace: Array[TraceStep]
      trace = Array.new
      run_metadata = Collection.deep_freeze(metadata)
      step_number = 0
      # @type var state: untyped
      state = fallback_state
      # @type var parent_checkpoint_id: String?
      parent_checkpoint_id = nil

      state, current_node, parent_checkpoint_id, enforce_head_cas, step_resumed, step_resume_value, step_interrupt_payload, step_interrupt_frame = yield

      while current_node != Graph::FINISH
        step_number += 1
        ensure_within_step_budget!(step_number, trace)

        begin
          state, next_node, trace_step = step_executor.call(
            node_name: current_node,
            state: state,
            step_number: step_number,
            metadata: run_metadata,
            trace: trace,
            resumed: step_resumed,
            resume_value: step_resume_value,
            interrupt_payload: step_interrupt_payload,
            interrupt_frame: step_interrupt_frame
          )
        rescue InterruptSignal => signal
          parent_checkpoint_id = checkpoint_session.record_interrupt(
            thread_id: thread_id,
            parent_id: parent_checkpoint_id,
            node_name: current_node,
            state: state,
            payload: signal.payload,
            trace_step: trace.last,
            step_number: step_number,
            trace: trace,
            frame: signal.frame,
            enforce_head_cas: enforce_head_cas
          )
          return RunResult.new(
            status: :interrupted,
            state: state,
            trace: trace.freeze,
            error: nil,
            thread_id: thread_id,
            checkpoint_id: parent_checkpoint_id,
            interrupt_payload: signal.payload
          )
        end

        step_resumed = false
        step_resume_value = nil
        step_interrupt_payload = nil
        step_interrupt_frame = nil

        trace << trace_step
        observer_dispatcher.notify(trace_step)
        parent_checkpoint_id = checkpoint_session.record_step(
          thread_id: thread_id,
          parent_id: parent_checkpoint_id,
          node_name: current_node,
          next_node: next_node,
          state: state,
          trace_step: trace_step,
          step_number: step_number,
          trace: trace,
          enforce_head_cas: enforce_head_cas
        )
        enforce_head_cas = true

        current_node = next_node
      end

      RunResult.new(
        status: :completed,
        state: state,
        trace: trace.freeze,
        error: nil,
        thread_id: thread_id,
        checkpoint_id: parent_checkpoint_id
      )
    rescue NodeExecutionError, RoutingError, MaxStepsExceededError, CheckpointError => e
      raise if raise_on_error

      RunResult.new(
        status: :failed,
        state: extract_failed_state(e, state),
        trace: e.trace,
        error: e,
        thread_id: thread_id,
        checkpoint_id: parent_checkpoint_id
      )
    end

    def ensure_within_step_budget!(step_number, trace)
      return if step_number <= graph.max_steps

      raise MaxStepsExceededError.new(max_steps: graph.max_steps, trace: trace)
    end

    def extract_failed_state(error, current_state)
      case error
      when NodeExecutionError, RoutingError
        error.state
      when CheckpointError
        error.state.nil? ? current_state : error.state
      else
        current_state
      end
    end
  end
end
