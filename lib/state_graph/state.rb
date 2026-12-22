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

    private

    def validate_message!(msg)
      return msg if msg.is_a?(Message)

      raise ConfigurationError, "State messages must be StateGraph::Message instances (got #{msg.class})"
    end
  end
end
