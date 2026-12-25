module StateGraph
  # @api private
  # Per-run state machine driving single-node steps, fan-out supersteps, interrupts, checkpoints, and error results.
  class Execution
    def initialize(
      graph:,
      step_executor:,
      fan_out_step:,
      observer_dispatcher:,
      checkpoint_session:,
      thread_id:,
      metadata:,
      raise_on_error:,
      events:
    )
      @graph = graph
      @step_executor = step_executor
      @fan_out_step = fan_out_step
      @observer_dispatcher = observer_dispatcher
      @checkpoint_session = checkpoint_session
      @thread_id = thread_id
      @metadata = Collection.deep_freeze(metadata)
      @raise_on_error = raise_on_error
      @events = events
      # @type var trace: Array[TraceStep]
      trace = Array.new
      @trace = trace
      @step_number = 0
      @state = nil
      @parent_checkpoint_id = nil
      @enforce_head_cas = false
      @current_node = nil
    end

    # Yields to resolve the StartPoint inside the error boundary so checkpoint lookup failures honor raise_on_error:.
    def call(fallback_state: nil, &resolve_start)
      self.state = fallback_state
      run_to_completion(&resolve_start)
    rescue NodeExecutionError, RoutingError, MaxStepsExceededError, CheckpointError, ReducerError => e
      fail_with(e)
    end

    private

    attr_reader :graph, :step_executor, :fan_out_step, :observer_dispatcher, :checkpoint_session,
                :thread_id, :metadata, :raise_on_error, :events, :trace
    attr_accessor :state, :step_number, :parent_checkpoint_id, :enforce_head_cas, :current_node

    def run_to_completion
      start = yield
      self.state = start.state
      self.parent_checkpoint_id = start.parent_checkpoint_id
      self.enforce_head_cas = start.enforce_head_cas

      frontier = Frontier.normalize(start.target)
      resume = start.resume

      until frontier.empty?
        advance_step!
        single = frontier.first
        frontier = if Frontier.single_node?(frontier) && !single.nil? && !single.is_a?(Send)
          run_node(single, resume)
        else
          run_fan_out(frontier)
        end
        resume = nil
      end

      finish
    rescue InterruptSignal => signal
      # Rescued here (not in #call) so CheckpointError during interrupt persistence honors raise_on_error:.
      pause(signal)
    end

    def advance_step!
      self.step_number += 1
      return if step_number <= graph.max_steps

      raise MaxStepsExceededError.new(max_steps: graph.max_steps, trace: trace)
    end

    def run_node(node_name, resume)
      self.current_node = node_name
      next_state, next_target, trace_step = step_executor.call(
        node_name: node_name,
        state: state,
        step_number: step_number,
        metadata: metadata,
        trace: trace,
        resumed: !resume.nil?,
        resume_value: resume&.value,
        interrupt_payload: resume&.payload,
        interrupt_frame: resume&.frame,
        stream_writer: events.token_writer(step_number: step_number, node_name: node_name)
      )

      self.state = next_state
      trace << trace_step
      observer_dispatcher.notify(trace_step)
      events.emit(
        :step_update,
        step_number: step_number,
        node_name: node_name,
        state: state,
        trace_step: trace_step,
        data: { next_node: trace_step.next_node }
      )

      next_frontier = Frontier.normalize(next_target)
      checkpoint!(node_name: node_name, frontier: next_frontier, trace_step: trace_step)
      next_frontier
    end

    def run_fan_out(frontier)
      result = fan_out_step.call(
        frontier: frontier,
        state: state,
        step_number: step_number,
        metadata: metadata,
        trace: trace,
        events: events
      )
      self.state = result.state
      checkpoint!(
        node_name: result.node_names.first,
        frontier: result.frontier,
        trace_step: trace.last,
        step_metadata: result.checkpoint_metadata
      )
      result.frontier
    end

    def checkpoint!(node_name:, frontier:, trace_step:, step_metadata: nil)
      self.parent_checkpoint_id = checkpoint_session.record_step(
        thread_id: thread_id,
        parent_id: parent_checkpoint_id,
        node_name: node_name,
        frontier: frontier,
        state: state,
        trace_step: trace_step,
        step_number: step_number,
        trace: trace,
        step_metadata: step_metadata,
        enforce_head_cas: enforce_head_cas
      )
      self.enforce_head_cas = true
    end

    def pause(signal)
      node = current_node
      raise ConfigurationError, "Interrupt raised outside an active node" if node.nil?

      self.parent_checkpoint_id = checkpoint_session.record_interrupt(
        thread_id: thread_id,
        parent_id: parent_checkpoint_id,
        node_name: node,
        state: state,
        payload: signal.payload,
        trace_step: trace.last,
        step_number: step_number,
        trace: trace,
        frame: signal.frame,
        enforce_head_cas: enforce_head_cas
      )
      events.emit(
        :interrupt,
        step_number: step_number,
        node_name: node,
        state: state,
        trace_step: trace.last,
        data: { payload: signal.payload }
      )
      result = RunResult.new(
        status: :interrupted,
        state: state,
        trace: trace.freeze,
        error: nil,
        thread_id: thread_id,
        checkpoint_id: parent_checkpoint_id,
        interrupt_payload: signal.payload
      )
      events.emit(:run_complete, step_number: step_number, state: state, data: { result: result })
      result
    end

    def finish
      result = RunResult.new(
        status: :completed,
        state: state,
        trace: trace.freeze,
        error: nil,
        thread_id: thread_id,
        checkpoint_id: parent_checkpoint_id
      )
      events.emit(:run_complete, step_number: step_number, state: state, data: { result: result })
      result
    end

    def fail_with(error)
      failed_state = extract_failed_state(error)
      events.emit(:error, step_number: step_number, state: failed_state, data: { error: error })
      raise if raise_on_error

      result = RunResult.new(
        status: :failed,
        state: failed_state,
        trace: error.trace,
        error: error,
        thread_id: thread_id,
        checkpoint_id: parent_checkpoint_id
      )
      events.emit(:run_complete, step_number: step_number, state: failed_state, data: { result: result })
      result
    end

    def extract_failed_state(error)
      case error
      when NodeExecutionError, RoutingError
        error.state
      when CheckpointError, ReducerError
        error.state.nil? ? state : error.state
      else
        state
      end
    end
  end
end
