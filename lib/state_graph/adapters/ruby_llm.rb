require "json"

module StateGraph
  module Adapters
    # Reference adapter translating StateGraph::Request into RubyLLM::Chat (~> 2.0) single-turn generations.
    # Provider-specific tool, thinking, usage, and error logic lives in nested capability subclasses.
    class RubyLLM < Base
      def initialize(
        chat_factory: nil,
        context: nil,
        provider: nil,
        assume_model_exists: false,
        fallbacks: [],
        drop_unsupported: false,
        cache_options: nil,
        strict: true
      )
        @chat_factory = chat_factory
        @context = context
        @provider = provider
        @assume_model_exists = !!assume_model_exists
        @fallbacks = StateGraph::Collection.wrap(fallbacks).dup.freeze
        @drop_unsupported = !!drop_unsupported
        @cache_options = cache_options
        @strict = !!strict
      end

      protected

      def prepare_call(request)
        chat = build_chat(request)
        apply_instructions(chat, request)
        apply_options(chat, request)
        append_messages(chat, request)
        chat
      end

      def perform_call(chat, _request)
        chat.generate
      end

      def normalize_response(raw_message, request:, duration_ms:)
        tool_calls = tools_adapter.decode_calls(raw_message, request: request)
        StateGraph::Response.new(
          content: serialize_content(raw_message.content),
          parsed: parse_structured_content(raw_message, request),
          model: raw_message.model_id || request.model,
          usage: usage_adapter.decode(raw_message, request: request),
          duration_ms: duration_ms,
          raw: raw_message,
          finish_reason: raw_message.respond_to?(:finish_reason) ? raw_message.finish_reason : nil,
          provider: raw_message.respond_to?(:provider) ? raw_message.provider : nil,
          tool_calls: tool_calls,
          thinking: thinking_adapter.decode(raw_message, request: request, tool_calls: tool_calls)
        )
      end

      private

      attr_reader :chat_factory, :context, :provider, :assume_model_exists, :fallbacks, :drop_unsupported, :cache_options, :strict

      def build_chat(request)
        return chat_factory.call(request) if chat_factory

        require "ruby_llm"
        # @type var options: Hash[Symbol, untyped]
        options = { model: request.model }
        options[:provider] = provider if provider
        options[:assume_model_exists] = true if assume_model_exists
        context ? context.chat(**options) : Object.const_get(:RubyLLM).chat(**options)
      end

      def apply_instructions(chat, request)
        last_index = request.system_instructions.length - 1
        request.system_instructions.each_with_index do |instruction, index|
          cache_boundary = request.cache && index == last_index
          boundary_value = cache_boundary ? (cache_options || true) : false
          chat.with_instructions(instruction, append: index.positive?, cache_until_here: boundary_value)
        end
      end

      def apply_options(chat, request)
        chat.with_temperature(request.temperature) unless request.temperature.nil?
        chat.with_max_output_tokens(request.max_output_tokens) unless request.max_output_tokens.nil?
        chat.with_schema(build_schema_payload(request)) unless request.json_schema.nil?
        tools_adapter.encode_definitions(request.tools, tool_choice: request.tool_choice, target: chat, request: request)
        apply_caching(chat) if request.cache
        chat.with_fallbacks(*fallbacks, drop_unsupported: drop_unsupported) if fallbacks.any? || drop_unsupported
      end

      def apply_caching(chat)
        cache_options ? chat.with_caching(cache_options) : chat.with_caching
      end

      def build_schema_payload(request)
        schema = request.json_schema
        return schema if schema.nil? || request.schema_name.nil? || schema.key?(:schema) || schema.key?("schema")

        { name: request.schema_name, schema: schema, strict: strict }
      end

      def append_messages(chat, request)
        request.messages.each do |message|
          attrs = build_message_attrs(chat, message, request)
          chat.add_message(**attrs)
        end
      end

      def build_message_attrs(chat, message, request)
        # @type var attrs: Hash[Symbol, untyped]
        attrs = { role: message.role, content: message.content }
        tools_adapter.encode_calls(message.tool_calls, target: attrs, request: request)
        attrs[:tool_call_id] = message.tool_call_id unless message.tool_call_id.nil?
        thinking_adapter.encode(message.thinking, target: attrs, request: request, context: chat)
        attrs
      end

      def parse_structured_content(raw_message, request)
        return nil unless request.json_schema

        parsed = raw_message.parsed
        parsed.is_a?(Hash) ? parsed : nil
      rescue JSON::ParserError
        nil
      end

      def serialize_content(value)
        case value
        when String then value
        when nil then ""
        when Hash, Array then JSON.generate(value)
        else value.to_s
        end
      end
    end
  end
end
