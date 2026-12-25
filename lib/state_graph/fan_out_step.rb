module StateGraph
  # @api private
  # Runs one Pregel fan-out superstep: dispatch branches, record trace steps, reduce outputs, and compute the next frontier.
  class FanOutStep
    Result = Data.define(:state, :frontier, :node_names, :checkpoint_metadata)

    def initialize(parallel_executor:, observer_dispatcher:, reducer:)
      @parallel_executor = parallel_executor
      @observer_dispatcher = observer_dispatcher
      @reducer = reducer
      freeze
    end

    def call(frontier:, state:, step_number:, metadata:, trace:, events:)
      tasks = build_tasks(frontier, state)
      outcomes = parallel_executor.call(
        tasks: tasks,
        step_number: step_number,
        metadata: metadata,
        trace: trace,
        on_token: token_callback(events, step_number)
      )

      branch_steps = record_outcomes(outcomes, step_number: step_number, trace: trace, events: events)
      raise_first_failure!(outcomes, step_number: step_number, state: state, trace: trace)

      merged = reduce(outcomes, base_state: state, step_number: step_number, trace: trace)
      next_frontier = Frontier.merge(outcomes.map(&:next_target))
      node_names = tasks.map(&:node_name).freeze

      events.emit(
        :fan_in,
        step_number: step_number,
        state: merged,
        data: { nodes: node_names, branch_count: tasks.size }
      )
      Result.new(
        state: merged,
        frontier: next_frontier,
        node_names: node_names,
        checkpoint_metadata: build_checkpoint_metadata(node_names, tasks.size, branch_steps)
      )
    end

    private

    attr_reader :parallel_executor, :observer_dispatcher, :reducer

    def build_tasks(frontier, state)
      frontier.each_with_index.map do |entry, index|
        input = entry.is_a?(Send) ? entry.state : state
        ParallelExecutor::Task.new(branch_index: index, node_name: Frontier.node_name_for(entry), input: input)
      end
    end

    def token_callback(events, step_number)
      return nil unless events.enabled?

      lambda do |task, chunk|
        events.emit(
          :token,
          step_number: step_number,
          node_name: task.node_name,
          data: { chunk: chunk, branch_index: task.branch_index }
        )
      end
    end

    def record_outcomes(outcomes, step_number:, trace:, events:)
      # @type var branch_steps: Array[TraceStep]
      branch_steps = []
      outcomes.each do |outcome|
        outcome.trace_steps.each do |step|
          tagged = step.with(
            metadata: step.metadata.merge(branch_index: outcome.task.branch_index, parallel: true)
          )
          trace << tagged
          branch_steps << tagged
          observer_dispatcher.notify(tagged)
          next unless outcome.completed?

          events.emit(
            :step_update,
            step_number: step_number,
            node_name: outcome.task.node_name,
            state: outcome.state,
            trace_step: tagged,
            data: { next_node: tagged.next_node, branch_index: outcome.task.branch_index, parallel: true }
          )
        end
      end
      branch_steps
    end

    def raise_first_failure!(outcomes, step_number:, state:, trace:)
      failure = outcomes.find(&:failed?)
      return if failure.nil?

      error = failure.error
      return if error.nil?

      rebuilt = case error
      when NodeExecutionError
        NodeExecutionError.new(error.message, node_name: error.node_name, step_number: step_number, state: state, trace: trace)
      when RoutingError
        RoutingError.new(error.message, node_name: error.node_name, step_number: step_number, state: state, trace: trace)
      end
      raise rebuilt, rebuilt.message, error.backtrace, cause: error.cause || error
    end

    def reduce(outcomes, base_state:, step_number:, trace:)
      branches = outcomes.map do |outcome|
        Reducer::Branch.new(
          branch_index: outcome.task.branch_index,
          node_name: outcome.task.node_name,
          input: outcome.task.input,
          output: outcome.state
        )
      end
      reducer.call(base_state, branches, step_number: step_number)
    rescue ReducerError => e
      rebuilt = ReducerError.new(
        e.message,
        step_number: step_number,
        state: base_state,
        trace: trace,
        conflict: e.conflict
      )
      raise rebuilt, rebuilt.message, e.backtrace, cause: e.cause
    end

    def build_checkpoint_metadata(node_names, branch_count, branch_steps)
      total_usage = branch_steps.reduce(Usage.new) do |acc, step|
        step_usage = step.metadata[:usage]
        step_usage.is_a?(Usage) ? acc + step_usage : acc
      end
      { parallel: true, nodes: node_names, branch_count: branch_count, usage: total_usage }
    end
  end
end
