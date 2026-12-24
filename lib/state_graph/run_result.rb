module StateGraph
  # Immutable aggregate result returned by Runner#call.
  RunResult = Data.define(:status, :state, :trace, :error, :thread_id, :checkpoint_id)

  class RunResult
    include TraceTelemetry

    def initialize(status:, state:, trace:, error: nil, thread_id: nil, checkpoint_id: nil)
      trace = trace.dup.freeze
      super
    end

    def completed?
      status == :completed
    end

    def failed?
      status == :failed
    end
  end
end
