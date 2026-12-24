module StateGraph
  # @api private
  # Executes a single graph node, its around_step hook chain, and its outgoing edge resolution.
  class StepExecutor
    def initialize(graph:, observer_dispatcher:, around_steps: [])
      around_step_list = Collection.wrap(around_steps)
      around_step_list.each do |hook|
        raise ConfigurationError, "around_step hooks must respond to #call" unless hook.respond_to?(:call)
      end

      @graph = graph
      @observer_dispatcher = observer_dispatcher
      @around_steps = around_step_list.dup.freeze
      freeze
    end

    def call(node_name:, state:, step_number:, metadata:, trace:)
      context = Context.new(step_number: step_number, node_name: node_name, metadata: metadata, trace: trace)
      started_at = Clock.utc_now
      started_mono = Clock.monotonic_ms
      # @type var completed_output: untyped
      completed_output = nil
      next_state, step_metadata = begin
        raw_output = invoke_node(graph.node_for(node_name), state, context) do |output|
          completed_output = output
        end
        unwrap_output(raw_output)
      rescue StandardError => e
        failed_step = TraceStep.new(
          step_number: step_number,
          node_name: node_name,
          status: :failed,
          duration_ms: Clock.elapsed_ms_since(started_mono),
          metadata: extract_failure_metadata(e, completed_output),
          error_class: e.class.name,
          error_message: e.message,
          started_at: started_at,
          finished_at: Clock.utc_now
        )
        trace << failed_step
        observer_dispatcher.notify(failed_step)
        raise NodeExecutionError.new(
          "Node #{node_name.inspect} failed at step #{step_number}: #{e.class}: #{e.message}",
          node_name: node_name,
          step_number: step_number,
          state: state,
          trace: trace
        )
      end

      duration_ms = Clock.elapsed_ms_since(started_mono)
      finished_at = Clock.utc_now
      next_node = resolve_next_node(
        node_name: node_name,
        next_state: next_state,
        context: context,
        step_number: step_number,
        duration_ms: duration_ms,
        step_metadata: step_metadata,
        trace: trace,
        started_at: started_at,
        finished_at: finished_at
      )

      trace_step = TraceStep.new(
        step_number: step_number,
        node_name: node_name,
        status: :completed,
        next_node: next_node,
        duration_ms: duration_ms,
        metadata: step_metadata,
        started_at: started_at,
        finished_at: finished_at
      )

      [ next_state, next_node, trace_step ]
    end

    private

    attr_reader :graph, :observer_dispatcher, :around_steps

    def resolve_next_node(
      node_name:,
      next_state:,
      context:,
      step_number:,
      duration_ms:,
      step_metadata:,
      trace:,
      started_at:,
      finished_at:
    )
      graph.next_node_for(node_name, next_state, context: context)
    rescue StandardError => e
      completed_step = TraceStep.new(
        step_number: step_number,
        node_name: node_name,
        status: :completed,
        next_node: nil,
        duration_ms: duration_ms,
        metadata: step_metadata,
        started_at: started_at,
        finished_at: finished_at
      )
      trace << completed_step
      observer_dispatcher.notify(completed_step)
      raise RoutingError.new(
        "Edge from #{node_name.inspect} failed at step #{step_number}: #{e.class}: #{e.message}",
        node_name: node_name,
        step_number: step_number,
        state: next_state,
        trace: trace
      )
    end

    def extract_failure_metadata(error, completed_output = nil)
      # @type var metadata: Hash[Symbol, untyped]
      metadata = {}
      if completed_output.is_a?(StepOutput) && !completed_output.metadata[:usage].nil?
        metadata[:usage] = completed_output.metadata[:usage]
      end
      case error
      when AdapterError
        metadata[:usage] = error.usage unless error.usage.nil?
        metadata[:attempts] = error.attempts unless error.attempts.nil?
        metadata[:retryable] = error.retryable?
        metadata[:status_code] = error.status_code unless error.status_code.nil?
      when ValidationExhaustedError
        metadata[:usage] = error.usage
        metadata[:attempts] = error.attempts
        metadata[:model] = error.model unless error.model.nil?
        metadata[:provider] = error.provider unless error.provider.nil?
        metadata[:finish_reason] = error.finish_reason unless error.finish_reason.nil?
        metadata[:raw_content] = error.raw_content unless error.raw_content.nil?
      end
      metadata
    end

    def invoke_node(node, state, context)
      if around_steps.empty?
        raw_output = node.call(state, context: context)
        yield(raw_output) if block_given?
        return raw_output
      end

      yielded = false
      completed = false
      raw_output = nil
      # @type var base: ^() -> untyped
      base = lambda do
        yielded = true
        raw_output = node.call(state, context: context)
        completed = true
        yield(raw_output) if block_given?
        raw_output
      end

      chain = around_steps.reverse.reduce(base) do |inner, hook|
        lambda do
          hook.call(context, state, &inner)
          raw_output
        end
      end

      chain.call
      unless completed
        message = if yielded
          "around_step hook for node #{context.node_name.inspect} swallowed an error and did not complete step execution"
        else
          "around_step hook for node #{context.node_name.inspect} did not yield to step execution"
        end
        raise ConfigurationError, message
      end

      raw_output
    end

    def unwrap_output(raw_output)
      return [ raw_output.state, raw_output.metadata ] if raw_output.is_a?(StepOutput)

      [ raw_output, {} ]
    end
  end
end
