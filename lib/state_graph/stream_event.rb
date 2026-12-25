module StateGraph
  # Immutable event emitted incrementally by Runner#stream and Runner#stream_resume.
  StreamEvent = Data.define(:type, :step_number, :node_name, :state, :trace_step, :data, :timestamp)

  class StreamEvent
    TYPES = %i[token step_update fan_in interrupt error run_complete].freeze

    def initialize(
      type:,
      step_number: nil,
      node_name: nil,
      state: nil,
      trace_step: nil,
      data: {},
      timestamp: Clock.utc_now
    )
      raise ConfigurationError, "Invalid StreamEvent type: #{type.inspect}" unless TYPES.include?(type)
      raise ConfigurationError, "StreamEvent data must be a Hash (got #{data.class})" unless data.is_a?(Hash)
      raise ConfigurationError, "StreamEvent timestamp must be a Time (got #{timestamp.class})" unless timestamp.is_a?(Time)

      data = data.dup.freeze
      timestamp = timestamp.getutc
      super
    end

    def token?
      type == :token
    end

    def step_update?
      type == :step_update
    end

    def fan_in?
      type == :fan_in
    end

    def interrupt?
      type == :interrupt
    end

    def error?
      type == :error
    end

    def run_complete?
      type == :run_complete
    end

    def chunk
      data[:chunk]
    end

    def result
      data[:result]
    end

    def error
      data[:error]
    end
  end
end
