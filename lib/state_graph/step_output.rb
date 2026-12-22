module StateGraph
  # Optional node return wrapper allowing telemetry metadata alongside the next state.
  StepOutput = Data.define(:state, :metadata)

  class StepOutput
    def initialize(state:, metadata: {})
      metadata = metadata.dup.freeze
      super
    end
  end
end
