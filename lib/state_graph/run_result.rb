module StateGraph
  # Immutable aggregate result returned by Runner#call and Runner#resume.
  RunResult = Data.define(:status, :state, :trace, :error, :thread_id, :checkpoint_id, :interrupt_payload)

  class RunResult
    include TraceTelemetry

    def initialize(
      status:,
      state:,
      trace:,
      error: nil,
      thread_id: nil,
      checkpoint_id: nil,
      interrupt_payload: nil
    )
      trace = trace.dup.freeze
      interrupt_payload = Collection.deep_freeze(interrupt_payload)
      super
    end

    def completed?
      status == :completed
    end

    def failed?
      status == :failed
    end

    def interrupted?
      status == :interrupted
    end
  end
end
