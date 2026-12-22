module StateGraph
  # Immutable aggregate result returned by Runner#call.
  RunResult = Data.define(:status, :state, :trace, :error)

  class RunResult
    include TraceTelemetry

    def initialize(status:, state:, trace:, error: nil)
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
