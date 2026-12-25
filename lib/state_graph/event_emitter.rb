module StateGraph
  # @api private
  # Emits StreamEvent records to an optional streaming sink without nil checks at call sites.
  class EventEmitter
    def initialize(sink = nil)
      @sink = sink
      freeze
    end

    NULL = new.freeze

    def self.for(sink)
      sink ? new(sink) : NULL
    end

    def enabled?
      !sink.nil?
    end

    def emit(type, step_number: nil, node_name: nil, state: nil, trace_step: nil, data: {})
      return unless enabled?

      sink.call(
        StreamEvent.new(
          type: type,
          step_number: step_number,
          node_name: node_name,
          state: state,
          trace_step: trace_step,
          data: data
        )
      )
    end

    def token_writer(step_number:, node_name:, branch_index: nil)
      return nil unless enabled?

      lambda do |chunk|
        emit(
          :token,
          step_number: step_number,
          node_name: node_name,
          data: { chunk: chunk, branch_index: branch_index }
        )
      end
    end

    private

    attr_reader :sink
  end
end
