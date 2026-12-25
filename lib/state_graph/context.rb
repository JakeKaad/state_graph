module StateGraph
  # Execution context passed to nodes that accept a context keyword argument.
  Context = Data.define(:step_number, :node_name, :metadata, :trace, :resume_value, :interrupt_payload, :resumed)

  class Context
    UNSET = Object.new.freeze
    private_constant :UNSET

    # @api private
    attr_reader :interrupt_frame

    def initialize(
      step_number:,
      node_name:,
      metadata: {},
      trace: [],
      resume_value: nil,
      interrupt_payload: nil,
      resumed: false,
      interrupt_frame: nil,
      stream_writer: nil
    )
      if !stream_writer.nil? && !stream_writer.respond_to?(:call)
        raise ConfigurationError, "stream_writer must respond to #call or be nil"
      end

      metadata = Collection.deep_freeze(metadata)
      trace = trace.dup.freeze
      resume_value = Collection.deep_freeze(resume_value)
      interrupt_payload = Collection.deep_freeze(interrupt_payload)
      resumed = !!resumed
      @interrupt_frame = Collection.deep_freeze(interrupt_frame)
      @stream_writer = stream_writer
      # Data.define's generated superclass accepts the 7 member keywords; RBS models Data without them.
      # steep:ignore:start
      super(
        step_number: step_number,
        node_name: node_name,
        metadata: metadata,
        trace: trace,
        resume_value: resume_value,
        interrupt_payload: interrupt_payload,
        resumed: resumed
      )
      # steep:ignore:end
    end

    def resumed?
      resumed
    end

    def streaming?
      !stream_writer.nil?
    end

    def emit_token(chunk)
      stream_writer&.call(Collection.deep_freeze(chunk))
      nil
    end

    def with(interrupt_frame: UNSET, **kwargs)
      return self if interrupt_frame.equal?(UNSET) && kwargs.empty?

      unknown = kwargs.keys - self.class.members
      unless unknown.empty?
        label = unknown.size > 1 ? "keywords" : "keyword"
        raise ArgumentError, "unknown #{label}: #{unknown.map(&:inspect).join(', ')}"
      end

      attrs = to_h.merge(kwargs)
      resolved_frame = if !interrupt_frame.equal?(UNSET)
        interrupt_frame
      elsif kwargs[:resumed] == false
        nil
      else
        @interrupt_frame
      end
      self.class.new(
        step_number: attrs[:step_number],
        node_name: attrs[:node_name],
        metadata: attrs[:metadata],
        trace: attrs[:trace],
        resume_value: attrs[:resume_value],
        interrupt_payload: attrs[:interrupt_payload],
        resumed: attrs[:resumed],
        interrupt_frame: resolved_frame,
        stream_writer: @stream_writer
      )
    end

    private

    attr_reader :stream_writer
  end
end
