require "json"

module StateGraph
  # Immutable representation of a tool invocation requested by an assistant message.
  ToolCall = Data.define(:id, :name, :arguments, :metadata)

  class ToolCall
    def self.coerce(value)
      case value
      when self then value
      when Hash
        attrs = Collection.symbolize_keys(value)
        # @type var empty_args: Hash[untyped, untyped]
        empty_args = {}
        # @type var empty_meta: Hash[Symbol | String, untyped]
        empty_meta = {}
        new(
          id: attrs[:id],
          name: attrs[:name],
          arguments: attrs.fetch(:arguments, empty_args),
          metadata: attrs.fetch(:metadata, empty_meta)
        )
      else
        raise ArgumentError, "ToolCall must be a StateGraph::ToolCall or Hash (got #{value.class})"
      end
    end

    def self.normalize_list!(raw_calls)
      # @type var seen: Hash[String, bool]
      seen = {}
      Collection.wrap(raw_calls).map do |tc|
        call = coerce(tc)
        raise ArgumentError, "Duplicate tool_call id '#{call.id}'" if seen.key?(call.id)

        seen[call.id] = true
        call
      end.freeze
    end

    def initialize(id:, name:, arguments: {}, metadata: {})
      id = id.to_s.strip
      raise ArgumentError, "ToolCall id must not be blank" if id.empty?

      id = id.frozen? ? id : id.dup.freeze
      name = name.to_s.strip
      raise ArgumentError, "ToolCall name must not be blank" if name.empty?

      name = name.frozen? ? name : name.dup.freeze

      raise ArgumentError, "ToolCall arguments must be a Hash (got #{arguments.class})" unless arguments.is_a?(Hash)
      raise ArgumentError, "ToolCall metadata must be a Hash (got #{metadata.class})" unless metadata.is_a?(Hash)

      arguments = Collection.deep_freeze(arguments)
      metadata = Collection.deep_freeze(Collection.symbolize_keys(metadata))
      super
    end

    def self.from_h(hash, decoder: nil)
      attrs = Collection.symbolize_keys(hash)
      decode_fn = decoder || ->(value) { JsonCodec.decode(value) }
      # @type var empty_args: Hash[untyped, untyped]
      empty_args = {}
      # @type var empty_meta: Hash[untyped, untyped]
      empty_meta = {}
      new(
        id: attrs.fetch(:id),
        name: attrs.fetch(:name),
        arguments: decode_fn.call(attrs.fetch(:arguments, empty_args)),
        metadata: decode_fn.call(attrs.fetch(:metadata, empty_meta))
      )
    end

    def as_json(_options = nil, encoder: nil, **_kwargs)
      encode_fn = encoder || ->(value) { JsonCodec.encode(value) }
      {
        "__sg_type__" => "ToolCall",
        "id" => id,
        "name" => name,
        "arguments" => encode_fn.call(arguments),
        "metadata" => encode_fn.call(metadata)
      }
    end

    def to_json(*args)
      args.empty? ? JSON.generate(as_json) : JSON.generate(as_json, args[0])
    end
  end

  # Immutable tool definition pairing provider-facing schema with an optional Ruby handler.
  Tool = Data.define(:name, :description, :parameters, :handler)

  class Tool
    def self.coerce(value)
      case value
      when self then value
      when Hash
        attrs = Collection.symbolize_keys(value)
        new(
          name: attrs[:name],
          description: attrs[:description],
          parameters: attrs[:parameters],
          handler: attrs[:handler]
        )
      else
        raise ConfigurationError, "Tool must be a StateGraph::Tool or Hash (got #{value.class})"
      end
    end

    def initialize(name:, description: nil, parameters: nil, handler: nil, &block)
      if !handler.nil? && block
        raise ConfigurationError, "Specify either handler: or a block, not both"
      end

      name = name.to_s.strip
      raise ConfigurationError, "Tool name must not be blank" if name.empty?

      description = description&.to_s
      parameters = normalize_parameters!(parameters)
      handler ||= block
      if !handler.nil? && !handler.respond_to?(:call)
        raise ConfigurationError, "Tool handler for '#{name}' must respond to #call"
      end

      super
    end

    def executable?
      !handler.nil?
    end

    def call(arguments, context: nil)
      raise ConfigurationError, "Tool '#{name}' has no executable handler" unless executable?

      Callable.call_with_optional_context(handler, arguments, context)
    end

    private

    def normalize_parameters!(value)
      return nil if value.nil?

      schema = value.respond_to?(:to_json_schema) ? value.to_json_schema : value
      return Collection.deep_freeze(schema) if schema.is_a?(Hash)

      raise ConfigurationError, "Tool parameters must be a Hash, respond to #to_json_schema, or be nil"
    end
  end
end
