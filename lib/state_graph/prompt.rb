require "json"

module StateGraph
  # Immutable prompt separating static cacheable system instructions from dynamic messages.
  Prompt = Data.define(:system_instructions, :messages)

  class Prompt
    def initialize(system_instructions: [], messages: [])
      system_instructions = Collection.wrap(system_instructions).map(&:to_s).freeze
      messages = Collection.wrap(messages).dup.freeze
      super
    end

    def self.from_h(hash, decoder: nil)
      attrs = Collection.symbolize_keys(hash)
      decode_fn = decoder || ->(value) { JsonCodec.decode(value) }
      # @type var empty_list: Array[untyped]
      empty_list = []
      raw_instructions = Collection.wrap(attrs.fetch(:system_instructions, empty_list))
      raw_messages = Collection.wrap(attrs.fetch(:messages, empty_list))
      new(system_instructions: decode_fn.call(raw_instructions), messages: decode_fn.call(raw_messages))
    end

    def as_json(_options = nil, encoder: nil, **_kwargs)
      encode_fn = encoder || ->(value) { JsonCodec.encode(value) }
      {
        "__sg_type__" => "Prompt",
        "system_instructions" => encode_fn.call(system_instructions),
        "messages" => encode_fn.call(messages)
      }
    end

    def to_json(*args)
      args.empty? ? JSON.generate(as_json) : JSON.generate(as_json, args[0])
    end
  end
end
