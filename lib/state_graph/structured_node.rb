module StateGraph
  # Reusable LLM node executing structured output calls with schema-validation reflection retries.
  class StructuredNode
    MAX_CORRECTION_CONTENT_CHARS = 4_000
    TRUNCATED_FINISH_REASONS = %i[max_tokens length].freeze

    def initialize(
      adapter:,
      model:,
      schema:,
      prompt_builder:,
      state_updater:,
      max_retries: 2,
      cache: false,
      temperature: nil,
      max_output_tokens: nil,
      capture_raw: false
    )
      validate_dependencies!(
        adapter: adapter,
        model: model,
        schema: schema,
        prompt_builder: prompt_builder,
        state_updater: state_updater,
        max_retries: max_retries,
        max_output_tokens: max_output_tokens
      )

      @adapter = adapter
      @model = model.respond_to?(:call) ? model : model.to_s
      @schema = schema
      @prompt_builder = prompt_builder
      @state_updater = state_updater
      @max_retries = max_retries
      @cache = !!cache
      @temperature = temperature
      @max_output_tokens = max_output_tokens
      @capture_raw = !!capture_raw
    end

    def call(state, context: nil)
      resolved_model = resolve_model(state, context)
      resolved_schema = resolve_schema(state, context)
      prompt = build_prompt(state, context)
      messages = prompt.messages.dup
      total_usage = Usage.new
      total_duration_ms = 0
      attempt = 0

      loop do
        request = build_request(
          model: resolved_model,
          schema: resolved_schema,
          system_instructions: prompt.system_instructions,
          messages: messages,
          context: context
        )
        response = complete_request(request, total_usage, attempt + 1)
        total_usage += response.usage
        total_duration_ms += response.duration_ms

        parsed, validation_error = try_parse(resolved_schema, response)
        if validation_error
          if attempt >= max_retries
            raise ValidationExhaustedError.new(
              attempts: attempt + 1,
              last_error: validation_error,
              usage: total_usage,
              model: response.model || resolved_model,
              provider: response.provider,
              finish_reason: response.finish_reason,
              raw_content: capture_raw ? response.content : nil,
              duration_ms: total_duration_ms
            )
          end

          messages.concat(correction_messages(response, validation_error))
          attempt += 1
          next
        end

        # state_updater runs outside the retry scope so its errors never trigger another paid LLM call.
        next_state = state_updater.call(state, parsed, response)
        return StepOutput.new(
          state: next_state,
          metadata: success_metadata(
            response: response,
            resolved_model: resolved_model,
            attempt: attempt,
            usage: total_usage,
            duration_ms: total_duration_ms
          )
        )
      end
    end

    private

    # Calls the adapter, enriching AdapterError with attempt count and prior usage without mutating it.
    def complete_request(request, usage_so_far, attempt_number)
      adapter.complete(request)
    rescue AdapterError => e
      enriched_usage = e.usage || (usage_so_far.total_tokens.positive? ? usage_so_far : nil)
      enriched_attempts = e.attempts || attempt_number
      raise e.with_context(usage: enriched_usage, attempts: enriched_attempts)
    end

    def try_parse(resolved_schema, response)
      [ parse_response(resolved_schema, response), nil ]
    rescue SchemaValidationError => e
      [ nil, e ]
    end

    attr_reader :adapter, :model, :schema, :prompt_builder, :state_updater, :max_retries, :cache, :temperature, :max_output_tokens, :capture_raw

    def validate_dependencies!(adapter:, model:, schema:, prompt_builder:, state_updater:, max_retries:, max_output_tokens:)
      raise ConfigurationError, "adapter must respond to #complete" unless adapter.respond_to?(:complete)
      if !model.respond_to?(:call) && model.to_s.strip.empty?
        raise ConfigurationError, "model must not be blank"
      end
      unless schema.respond_to?(:call) || (schema.respond_to?(:to_json_schema) && schema.respond_to?(:parse))
        raise ConfigurationError, "schema must respond to #to_json_schema and #parse (or #call)"
      end
      raise ConfigurationError, "prompt_builder must respond to #call" unless prompt_builder.respond_to?(:call)
      raise ConfigurationError, "state_updater must respond to #call" unless state_updater.respond_to?(:call)
      raise ConfigurationError, "max_retries must be a non-negative Integer" unless max_retries.is_a?(Integer) && max_retries >= 0
      if !max_output_tokens.nil? && !(max_output_tokens.is_a?(Integer) && max_output_tokens.positive?)
        raise ConfigurationError, "max_output_tokens must be a positive Integer"
      end
    end

    def resolve_model(state, context)
      resolved = model.respond_to?(:call) ? Callable.call_with_optional_context(model, state, context) : model
      text = resolved.to_s.strip
      raise ConfigurationError, "resolved model must not be blank" if text.empty?

      text
    end

    def resolve_schema(state, context)
      resolved = schema.respond_to?(:call) ? Callable.call_with_optional_context(schema, state, context) : schema
      return resolved if resolved.respond_to?(:to_json_schema) && resolved.respond_to?(:parse)

      raise ConfigurationError, "resolved schema must respond to #to_json_schema and #parse"
    end

    def build_prompt(state, context)
      prompt = Callable.call_with_optional_context(prompt_builder, state, context)
      return prompt if prompt.is_a?(Prompt)

      raise ConfigurationError, "prompt_builder must return a StateGraph::Prompt"
    end

    def build_request(model:, schema:, system_instructions:, messages:, context:)
      schema_name = schema.respond_to?(:name) ? schema.name : nil
      Request.new(
        model: model,
        system_instructions: system_instructions,
        messages: messages,
        json_schema: schema.to_json_schema,
        cache: cache,
        temperature: temperature,
        metadata: context&.metadata || {},
        max_output_tokens: max_output_tokens,
        schema_name: schema_name
      )
    end

    def parse_response(resolved_schema, response)
      candidate = response.parsed.nil? ? response.content : response.parsed
      resolved_schema.parse(candidate)
    end

    def correction_messages(response, error)
      [
        Message.assistant(truncate_correction_content(response.content.to_s)),
        Message.user(build_correction_prompt(response, error))
      ]
    end

    def truncate_correction_content(text)
      return text if text.length <= MAX_CORRECTION_CONTENT_CHARS

      "#{text[0, MAX_CORRECTION_CONTENT_CHARS]}... [truncated]"
    end

    def build_correction_prompt(response, error)
      if TRUNCATED_FINISH_REASONS.include?(response.finish_reason)
        "Your previous response was truncated at the output token limit (#{response.finish_reason}) and failed validation (#{error.message}). " \
          "Return a shorter, complete, valid JSON object matching the required schema."
      else
        "Your previous response failed schema validation: #{error.message}. Return ONLY valid JSON matching the required schema."
      end
    end

    def success_metadata(response:, resolved_model:, attempt:, usage:, duration_ms:)
      metadata = {
        model: response.model || resolved_model,
        provider: response.provider,
        finish_reason: response.finish_reason,
        attempts: attempt + 1,
        retries: attempt,
        usage: usage,
        duration_ms: duration_ms
      }
      metadata[:raw_content] = response.content if capture_raw
      metadata
    end
  end
end
