require "json"

module StateGraph
  # Immutable chat turn passed inside a Request or Prompt.
  Message = Data.define(:role, :content, :tool_calls, :tool_call_id, :thinking)

  class Message
    VALID_ROLES = %i[user assistant system tool].freeze

    def self.user(content)
      new(role: :user, content: content)
    end

    def self.assistant(content = "", tool_calls: [], thinking: nil)
      new(role: :assistant, content: content, tool_calls: tool_calls, thinking: thinking)
    end

    def self.system(content)
      new(role: :system, content: content)
    end

    def self.tool(content, tool_call_id:)
      new(role: :tool, content: content, tool_call_id: tool_call_id)
    end

    def initialize(role:, content: "", tool_calls: [], tool_call_id: nil, thinking: nil)
      role = role.to_sym
      unless VALID_ROLES.include?(role)
        raise ArgumentError, "Unsupported message role '#{role}'. Expected one of: #{VALID_ROLES.join(', ')}"
      end

      content = content.to_s
      content = content.frozen? ? content : content.dup.freeze
      tool_calls = ToolCall.normalize_list!(tool_calls)
      normalized_id = tool_call_id&.to_s&.strip
      tool_call_id = if normalized_id.nil? || normalized_id.empty?
        nil
      else
        normalized_id.frozen? ? normalized_id : normalized_id.dup.freeze
      end
      thinking = Thinking.coerce(thinking)

      validate_role_fields!(role: role, tool_calls: tool_calls, tool_call_id: tool_call_id, thinking: thinking)
      super
    end

    def tool_calls?
      !tool_calls.empty?
    end

    def self.from_h(hash, decoder: nil)
      attrs = Collection.symbolize_keys(hash)
      decode_fn = decoder || ->(value) { JsonCodec.decode(value) }
      # @type var empty_calls: Array[untyped]
      empty_calls = []
      raw_calls = Collection.wrap(attrs.fetch(:tool_calls, empty_calls))
      raw_thinking = attrs[:thinking]
      new(
        role: attrs.fetch(:role),
        content: attrs.fetch(:content, ""),
        tool_calls: decode_fn.call(raw_calls),
        tool_call_id: attrs[:tool_call_id],
        thinking: raw_thinking.nil? ? nil : decode_fn.call(raw_thinking)
      )
    end

    def as_json(_options = nil, encoder: nil, **_kwargs)
      encode_fn = encoder || ->(value) { JsonCodec.encode(value) }
      {
        "__sg_type__" => "Message",
        "role" => role.to_s,
        "content" => content,
        "tool_calls" => encode_fn.call(tool_calls),
        "tool_call_id" => tool_call_id,
        "thinking" => thinking.nil? ? nil : encode_fn.call(thinking)
      }
    end

    def to_json(*args)
      args.empty? ? JSON.generate(as_json) : JSON.generate(as_json, args[0])
    end

    private

    def validate_role_fields!(role:, tool_calls:, tool_call_id:, thinking:)
      raise ArgumentError, "Tool messages require a non-blank tool_call_id" if role == :tool && tool_call_id.nil?
      raise ArgumentError, "Only :tool messages may set tool_call_id" if role != :tool && !tool_call_id.nil?
      raise ArgumentError, "Only :assistant messages may set tool_calls" if role != :assistant && tool_calls.any?
      raise ArgumentError, "Only :assistant messages may set thinking" if role != :assistant && !thinking.nil?
    end
  end
end
