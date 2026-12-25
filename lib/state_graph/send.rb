require "json"

module StateGraph
  # Immutable directive emitted by a conditional router to dispatch a specific node with custom state.
  Send = Data.define(:node_name, :state)

  class Send
    def initialize(node_name:, state:)
      node_name = validate_node_name!(node_name)
      state = Collection.deep_freeze(state)
      super
    end

    def self.from_h(hash, decoder: nil)
      attrs = Collection.symbolize_keys(hash)
      decode_fn = decoder || ->(value) { JsonCodec.decode(value) }
      new(node_name: decode_fn.call(attrs[:node_name]), state: decode_fn.call(attrs[:state]))
    end

    def as_json(_options = nil, encoder: nil, **_kwargs)
      encode_fn = encoder || ->(value) { JsonCodec.encode(value) }
      {
        "__sg_type__" => "Send",
        "node_name" => encode_fn.call(node_name),
        "state" => encode_fn.call(state)
      }
    end

    def to_json(*args)
      args.empty? ? JSON.generate(as_json) : JSON.generate(as_json, args[0])
    end

    private

    def validate_node_name!(value)
      case value
      when Symbol
        raise ConfigurationError, "Send node_name must be a non-empty Symbol or String" if value.to_s.strip.empty?
        if value == StateGraph::FINISH
          raise ConfigurationError, "Send node_name cannot be reserved FINISH sentinel '#{StateGraph::FINISH.inspect}'"
        end

        value
      when String
        raise ConfigurationError, "Send node_name must be a non-empty Symbol or String" if value.strip.empty?

        value.frozen? ? value : value.dup.freeze
      else
        raise ConfigurationError, "Send node_name must be a non-empty Symbol or String"
      end
    end
  end
end
