module StateGraph
  # Immutable provider-agnostic LLM request passed to Adapters::Base#complete.
  Request = Data.define(
    :model,
    :system_instructions,
    :messages,
    :json_schema,
    :cache,
    :temperature,
    :metadata,
    :max_output_tokens,
    :schema_name,
    :tools,
    :tool_choice
  )

  class Request
    VALID_TOOL_CHOICE_MODES = %i[auto none required].freeze

    def initialize(
      model:,
      messages:,
      system_instructions: [],
      json_schema: nil,
      cache: false,
      temperature: nil,
      metadata: {},
      max_output_tokens: nil,
      schema_name: nil,
      tools: [],
      tool_choice: nil
    )
      if !max_output_tokens.nil? && !(max_output_tokens.is_a?(Integer) && max_output_tokens.positive?)
        raise ConfigurationError, "max_output_tokens must be a positive Integer"
      end

      model = model.to_s
      system_instructions = Collection.wrap(system_instructions).map(&:to_s).freeze
      messages = Collection.wrap(messages).dup.freeze
      cache = !!cache
      metadata = metadata.dup.freeze
      normalized_schema_name = schema_name&.to_s&.strip
      schema_name = normalized_schema_name.nil? || normalized_schema_name.empty? ? nil : normalized_schema_name
      tools = self.class.normalize_tools!(tools)
      tool_choice = self.class.normalize_tool_choice!(tool_choice, tools)
      super
    end

    class << self
      def normalize_tools!(raw_tools)
        # @type var seen: Hash[String, bool]
        seen = {}
        Collection.wrap(raw_tools).map do |entry|
          tool = Tool.coerce(entry)
          raise ConfigurationError, "Duplicate tool name '#{tool.name}'" if seen.key?(tool.name)

          seen[tool.name] = true
          tool
        end.freeze
      end

      def normalize_tool_choice!(choice, normalized_tools)
        case choice
        when nil then nil
        when Tool
          ensure_tool_declared!(choice.name, normalized_tools)
          choice.name
        when Symbol, String
          normalize_string_tool_choice!(choice.to_s.strip, normalized_tools)
        else
          raise ConfigurationError, "tool_choice must be nil, Symbol, String, or StateGraph::Tool"
        end
      end

      private

      def normalize_string_tool_choice!(text, normalized_tools)
        raise ConfigurationError, "tool_choice must not be blank" if text.empty?

        mode = text.to_sym
        if VALID_TOOL_CHOICE_MODES.include?(mode)
          if mode == :required && normalized_tools.empty?
            raise ConfigurationError, "tool_choice :required requires at least one tool"
          end

          return mode
        end

        ensure_tool_declared!(text, normalized_tools)
        text.freeze
      end

      def ensure_tool_declared!(name, normalized_tools)
        return if normalized_tools.any? { |tool| tool.name == name }

        raise ConfigurationError, "tool_choice '#{name}' does not match any declared tool"
      end
    end
  end
end
