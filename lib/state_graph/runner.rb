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
    # max_concurrency: bounded thread pool size for parallel fan-out supersteps (1 runs sequentially).
    def initialize(
      graph:,
      observers: [],
      on_observer_error: DEFAULT_OBSERVER_ERROR_HANDLER,
      around_step: [],
      checkpointer: nil,
      max_concurrency: 4
    )
      raise ConfigurationError, "graph must be a StateGraph::Graph" unless graph.is_a?(Graph)
      unless max_concurrency.is_a?(Integer) && max_concurrency.positive?
        raise ConfigurationError, "max_concurrency must be a positive Integer"
      end

      @graph = graph
      @observer_dispatcher = ObserverDispatcher.new(observers: observers, on_error: on_observer_error)
      @step_executor = StepExecutor.new(
        graph: graph,
        observer_dispatcher: @observer_dispatcher,
        around_steps: around_step
      )
      parallel_executor = ParallelExecutor.new(step_executor: @step_executor, max_concurrency: max_concurrency)
      @fan_out_step = FanOutStep.new(
        parallel_executor: parallel_executor,
        observer_dispatcher: @observer_dispatcher,
        reducer: graph.reducer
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
      run_call(
        initial_state,
        metadata: metadata,
        raise_on_error: raise_on_error,
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        event_sink: nil
      )
    end

    # Streams StreamEvent updates lazily via Enumerator (no block) or yields inline returning RunResult (with block).
    def stream(initial_state = UNSET, metadata: {}, raise_on_error: true, thread_id: nil, checkpoint_id: nil, &block)
      checkpoint_session.validate_call_options!(thread_id: thread_id, checkpoint_id: checkpoint_id)
      unless block
        return to_enum(
          :stream,
          initial_state,
          metadata: metadata,
          raise_on_error: raise_on_error,
          thread_id: thread_id,
          checkpoint_id: checkpoint_id
        )
      end

      run_call(
        initial_state,
        metadata: metadata,
        raise_on_error: raise_on_error,
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        event_sink: block
      )
    end

    # Resumes an interrupted thread from its head checkpoint (verifying checkpoint_id: when provided).
    # Replays the interrupted node with Context#resumed? == true, #resume_value, and #interrupt_payload.
    def resume(thread_id:, input: nil, checkpoint_id: nil, metadata: {}, raise_on_error: true)
      run_resume(
        thread_id: thread_id,
        input: input,
        checkpoint_id: checkpoint_id,
        metadata: metadata,
        raise_on_error: raise_on_error,
        event_sink: nil
      )
    end

    # Streams StreamEvent updates while resuming an interrupted thread.
    def stream_resume(thread_id:, input: nil, checkpoint_id: nil, metadata: {}, raise_on_error: true, &block)
      checkpoint_session.validate_resume_options!(thread_id: thread_id, checkpoint_id: checkpoint_id)
      unless block
        return to_enum(
          :stream_resume,
          thread_id: thread_id,
          input: input,
          checkpoint_id: checkpoint_id,
          metadata: metadata,
          raise_on_error: raise_on_error
        )
      end

      run_resume(
        thread_id: thread_id,
        input: input,
        checkpoint_id: checkpoint_id,
        metadata: metadata,
        raise_on_error: raise_on_error,
        event_sink: block
      )
    end

    private

    attr_reader :graph, :observer_dispatcher, :step_executor, :fan_out_step, :checkpoint_session

    def run_call(initial_state, metadata:, raise_on_error:, thread_id:, checkpoint_id:, event_sink:)
      normalized_thread_id, normalized_checkpoint_id = checkpoint_session.validate_call_options!(
        thread_id: thread_id,
        checkpoint_id: checkpoint_id
      )
      fallback_state = initial_state.equal?(UNSET) ? nil : initial_state
      execution = build_execution(
        thread_id: normalized_thread_id,
        metadata: metadata,
        raise_on_error: raise_on_error,
        event_sink: event_sink
      )

      execution.call(fallback_state: fallback_state) do
        checkpoint_session.resolve_start(
          initial_state: initial_state,
          thread_id: normalized_thread_id,
          checkpoint_id: normalized_checkpoint_id
        )
      end
    end

    def run_resume(thread_id:, input:, checkpoint_id:, metadata:, raise_on_error:, event_sink:)
      normalized_thread_id, normalized_checkpoint_id = checkpoint_session.validate_resume_options!(
        thread_id: thread_id,
        checkpoint_id: checkpoint_id
      )
      execution = build_execution(
        thread_id: normalized_thread_id,
        metadata: metadata,
        raise_on_error: raise_on_error,
        event_sink: event_sink
      )

      execution.call do
        checkpoint_session.resolve_resume(
          thread_id: normalized_thread_id,
          checkpoint_id: normalized_checkpoint_id,
          input: input
        )
      end
    end

    def build_execution(thread_id:, metadata:, raise_on_error:, event_sink:)
      Execution.new(
        graph: graph,
        step_executor: step_executor,
        fan_out_step: fan_out_step,
        observer_dispatcher: observer_dispatcher,
        checkpoint_session: checkpoint_session,
        thread_id: thread_id,
        metadata: metadata,
        raise_on_error: raise_on_error,
        events: EventEmitter.for(event_sink)
      )
    end
  end
end
