module StateGraph
  # @api private
  # Executes a superstep fan-out frontier inline or across a bounded worker thread pool.
  # Worker threads never invoke caller-supplied callbacks or Fiber yields directly.
  class ParallelExecutor
    Task = Data.define(:branch_index, :node_name, :input)
    Outcome = Data.define(:task, :status, :state, :next_target, :trace_steps, :error)

    class Outcome
      def self.completed(task, state:, next_target:, trace_step:)
        new(task: task, status: :completed, state: state, next_target: next_target, trace_steps: [ trace_step ], error: nil)
      end

      def self.failed(task, error:, trace_steps:)
        new(task: task, status: :failed, state: error.state, next_target: nil, trace_steps: trace_steps, error: error)
      end

      def self.skipped(task)
        new(task: task, status: :skipped, state: nil, next_target: nil, trace_steps: [], error: nil)
      end

      def completed?
        status == :completed
      end

      def failed?
        status == :failed
      end

      def skipped?
        status == :skipped
      end
    end

    # Narrow mutex-guarded flag shared across worker threads to halt unstarted tasks.
    class Cancellation
      def initialize
        @mutex = Mutex.new
        @cancelled = false
      end

      def cancel!
        mutex.synchronize { @cancelled = true }
      end

      def cancelled?
        mutex.synchronize { @cancelled }
      end

      private

      attr_reader :mutex
    end
    private_constant :Cancellation

    def initialize(step_executor:, max_concurrency:)
      @step_executor = step_executor
      @max_concurrency = max_concurrency
      freeze
    end

    def call(tasks:, step_number:, metadata:, trace:, on_token: nil)
      if max_concurrency == 1 || tasks.size == 1
        execute_inline(tasks: tasks, step_number: step_number, metadata: metadata, trace: trace, on_token: on_token)
      else
        execute_threaded(tasks: tasks, step_number: step_number, metadata: metadata, trace: trace, on_token: on_token)
      end
    end

    private

    attr_reader :step_executor, :max_concurrency

    def execute_inline(tasks:, step_number:, metadata:, trace:, on_token:)
      # @type var outcomes: Array[Outcome]
      outcomes = []
      failed = false

      tasks.each do |task|
        if failed
          outcomes << Outcome.skipped(task)
          next
        end

        writer = on_token ? ->(chunk) { on_token.call(task, chunk) } : nil
        outcome = run_task(
          task: task,
          step_number: step_number,
          metadata: metadata,
          trace: trace,
          stream_writer: writer
        )
        failed = true if outcome.failed?
        outcomes << outcome
      end

      outcomes
    end

    def execute_threaded(tasks:, step_number:, metadata:, trace:, on_token:)
      work = Thread::Queue.new
      tasks.each { |task| work << task }
      work.close

      events = Thread::Queue.new
      cancellation = Cancellation.new
      worker_count = [ max_concurrency, tasks.size ].min
      emit_tokens = !on_token.nil?
      threads = Array.new(worker_count) do
        spawn_worker(
          work: work,
          events: events,
          cancellation: cancellation,
          step_number: step_number,
          metadata: metadata,
          trace: trace,
          emit_tokens: emit_tokens
        )
      end

      drain_events(events: events, expected_count: tasks.size, on_token: on_token)
    ensure
      cancellation&.cancel!
      threads&.each(&:join)
    end

    def spawn_worker(work:, events:, cancellation:, step_number:, metadata:, trace:, emit_tokens:)
      thread = Thread.new do
        while (task = work.pop)
          if cancellation.cancelled?
            events << [ :done, Outcome.skipped(task) ]
            next
          end

          writer = emit_tokens ? ->(chunk) { events << [ :token, task, chunk ] } : nil
          outcome = run_task(
            task: task,
            step_number: step_number,
            metadata: metadata,
            trace: trace,
            stream_writer: writer
          )
          cancellation.cancel! if outcome.failed?
          events << [ :done, outcome ]
        end
      rescue Exception => e # rubocop:disable Lint/RescueException
        events << [ :fatal, e ]
      end
      thread.report_on_exception = false
      thread
    end

    def drain_events(events:, expected_count:, on_token:)
      # @type var outcomes: Array[Outcome]
      outcomes = []
      while outcomes.size < expected_count
        case events.pop
        in [ :token, task, chunk ]
          on_token&.call(task, chunk)
        in [ :done, outcome ]
          outcomes << outcome
        in [ :fatal, error ]
          raise error
        end
      end
      outcomes.sort_by { |outcome| outcome.task.branch_index }
    end

    def run_task(task:, step_number:, metadata:, trace:, stream_writer:)
      base_len = trace.size
      local_trace = trace.dup
      begin
        next_state, next_target, trace_step = execute_branch(
          task: task,
          step_number: step_number,
          metadata: metadata,
          local_trace: local_trace,
          base_len: base_len,
          stream_writer: stream_writer
        )
        Outcome.completed(task, state: next_state, next_target: next_target, trace_step: trace_step)
      rescue NodeExecutionError, RoutingError => e
        Outcome.failed(task, error: e, trace_steps: e.trace.drop(base_len))
      end
    end

    def execute_branch(task:, step_number:, metadata:, local_trace:, base_len:, stream_writer:)
      step_executor.call(
        node_name: task.node_name,
        state: task.input,
        step_number: step_number,
        metadata: metadata,
        trace: local_trace,
        stream_writer: stream_writer,
        notify_observers: false
      )
    rescue InterruptSignal
      # Raising inside the rescue attaches the original InterruptSignal as #cause automatically.
      raise unsupported_interrupt_error(task, step_number, local_trace, base_len)
    end

    def unsupported_interrupt_error(task, step_number, local_trace, base_len)
      message = "Node #{task.node_name.inspect} at step #{step_number}: " \
                "StateGraph.interrupt is not supported inside parallel fan-out branches; " \
                "interrupt before the fan-out or after fan-in"
      new_steps = local_trace.drop(base_len).map do |step|
        if step.status == :interrupted
          step.with(status: :failed, error_class: "StateGraph::InterruptSignal", error_message: message)
        else
          step
        end
      end
      NodeExecutionError.new(
        message,
        node_name: task.node_name,
        step_number: step_number,
        state: task.input,
        trace: local_trace.first(base_len) + new_steps
      )
    end
  end
end
