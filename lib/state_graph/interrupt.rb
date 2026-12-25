module StateGraph
  # Control-flow signal raised by StateGraph.interrupt to pause execution cleanly for HITL approval.
  # Inherits from StandardError (not StateGraph::Error) so generic Error rescues never swallow interrupts.
  class InterruptSignal < StandardError
    attr_reader :payload
    # @api private
    attr_reader :frame

    def initialize(payload = nil, message = "Graph execution interrupted", frame: nil)
      @payload = Collection.deep_freeze(payload)
      @frame = Collection.deep_freeze(frame)
      super(message)
    end

    # @api private
    def with_frame(frame)
      enriched = self.class.new(payload, message, frame: frame)
      enriched.set_backtrace(backtrace) if backtrace
      enriched
    end
  end

  # Pauses graph execution at the current node, persisting an interrupted checkpoint when checkpointing is enabled.
  def self.interrupt(payload = nil)
    raise InterruptSignal.new(payload)
  end
end
