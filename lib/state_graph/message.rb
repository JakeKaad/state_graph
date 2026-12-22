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
      tool_calls = ToolCall.normalize_list!(tool_calls)
      normalized_id = tool_call_id&.to_s&.strip
      tool_call_id = normalized_id.nil? || normalized_id.empty? ? nil : normalized_id
      thinking = Thinking.coerce(thinking)

      validate_role_fields!(role: role, tool_calls: tool_calls, tool_call_id: tool_call_id, thinking: thinking)
      super
    end

    def tool_calls?
      !tool_calls.empty?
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
