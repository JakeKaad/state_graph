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

    def history(thread_id:, limit: nil)
      checkpoint_session.history(thread_id: thread_id, limit: limit)
    end

    def call(initial_state = UNSET, metadata: {}, raise_on_error: true, thread_id: nil, checkpoint_id: nil)
      normalized_thread_id, normalized_checkpoint_id = checkpoint_session.validate_call_options!(
        thread_id: thread_id,
        checkpoint_id: checkpoint_id
      )

      # @type var trace: Array[TraceStep]
      trace = Array.new
      run_metadata = metadata.dup.freeze
      step_number = 0
      # @type var state: untyped
      state = initial_state.equal?(UNSET) ? nil : initial_state
      # @type var parent_checkpoint_id: String?
      parent_checkpoint_id = nil
      enforce_head_cas = true

      state, current_node, parent_checkpoint_id, enforce_head_cas = checkpoint_session.resolve_start(
        initial_state: initial_state,
        thread_id: normalized_thread_id,
        checkpoint_id: normalized_checkpoint_id
      )

      while current_node != Graph::FINISH
        step_number += 1
        ensure_within_step_budget!(step_number, trace)

        state, next_node, trace_step = step_executor.call(
          node_name: current_node,
          state: state,
          step_number: step_number,
          metadata: run_metadata,
          trace: trace
        )

        trace << trace_step
        observer_dispatcher.notify(trace_step)
        parent_checkpoint_id = checkpoint_session.record_step(
          thread_id: normalized_thread_id,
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
        thread_id: normalized_thread_id,
        checkpoint_id: parent_checkpoint_id
      )
    rescue NodeExecutionError, RoutingError, MaxStepsExceededError, CheckpointError => e
      raise if raise_on_error

      RunResult.new(
        status: :failed,
        state: extract_failed_state(e, state),
        trace: e.trace,
        error: e,
        thread_id: normalized_thread_id,
        checkpoint_id: parent_checkpoint_id
      )
    end

    private

    attr_reader :graph, :observer_dispatcher, :step_executor, :checkpoint_session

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
