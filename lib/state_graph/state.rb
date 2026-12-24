require "json"

module StateGraph
  # Unified immutable conversation state carrying validated Message history and symbol-keyed data.
  State = Data.define(:messages, :data)

  class State
    def initialize(messages: [], data: {})
      messages = Collection.wrap(messages).map { |msg| validate_message!(msg) }.freeze
      raise ConfigurationError, "State data must be a Hash (got #{data.class})" unless data.is_a?(Hash)

      data = Collection.deep_freeze(Collection.symbolize_keys(data))
      super
    end

    def append_messages(*new_messages)
      additions = new_messages.flatten(1).map { |msg| validate_message!(msg) }
      with(messages: (messages + additions).freeze)
    end

    def last_message
      messages.last
    end

    def thinking
      messages.filter_map(&:thinking).freeze
    end

    def [](key)
      normalized_key = key.respond_to?(:to_sym) ? key.to_sym : key
      data[normalized_key]
    end

    def merge_data(updates)
      raise ConfigurationError, "State data updates must be a Hash (got #{updates.class})" unless updates.is_a?(Hash)

      with(data: Collection.deep_freeze(data.merge(Collection.symbolize_keys(updates))))
    end

    def self.from_h(hash, decoder: nil)
      attrs = Collection.symbolize_keys(hash)
      decode_fn = decoder || ->(value) { JsonCodec.decode(value) }
      # @type var empty_messages: Array[untyped]
      empty_messages = []
      # @type var empty_data: Hash[untyped, untyped]
      empty_data = {}
      raw_messages = Collection.wrap(attrs.fetch(:messages, empty_messages))
      raw_data = attrs.fetch(:data, empty_data)
      new(messages: decode_fn.call(raw_messages), data: decode_fn.call(raw_data))
    end

    def as_json(_options = nil, encoder: nil, **_kwargs)
      encode_fn = encoder || ->(value) { JsonCodec.encode(value) }
      {
        "__sg_type__" => "State",
        "messages" => encode_fn.call(messages),
        "data" => encode_fn.call(data)
      }
    end

    def to_json(*args)
      args.empty? ? JSON.generate(as_json) : JSON.generate(as_json, args[0])
    end

    private

    def validate_message!(msg)
      return msg if msg.is_a?(Message)

      raise ConfigurationError, "State messages must be StateGraph::Message instances (got #{msg.class})"
    end
  end
end
