module StateGraph
  module Adapters
    class RubyLLM < Base
      # RubyLLM reasoning/thinking codec preserving provider signatures and replay usage entries.
      class Thinking < Adapters::Thinking
        private

        def encode_thinking(thinking, target:, request:, context:)
          target[:thinking] = { text: thinking.text, signature: thinking.signature }
          target[:raw_reasoning] = thinking.raw_blocks if thinking.raw_blocks
          target[:provider] = thinking.provider if thinking.provider
          usage_entries = build_replay_usage_entries(context, thinking, request)
          target[:usage_entries] = usage_entries if usage_entries
          target
        end

        def decode_thinking(raw_message, request:, tool_calls:)
          raw_thinking = raw_message.respond_to?(:thinking) ? raw_message.thinking : nil
          normalized_thinking = raw_thinking.is_a?(Hash) ? StateGraph::Collection.symbolize_keys(raw_thinking) : raw_thinking
          text = extract_thinking_field(normalized_thinking, :text)
          signature = extract_thinking_field(normalized_thinking, :signature)
          if signature.nil?
            call_with_sig = tool_calls.find { |call| !call.metadata[:thought_signature].nil? }
            signature = call_with_sig&.metadata&.fetch(:thought_signature, nil)
          end
          raw_blocks = raw_message.respond_to?(:raw_reasoning) ? raw_message.raw_reasoning : nil
          raw_blocks = nil unless raw_blocks.is_a?(Hash) || raw_blocks.is_a?(Array)
          msg_provider = raw_message.respond_to?(:provider) ? raw_message.provider : nil
          msg_model = raw_message.respond_to?(:model_id) ? raw_message.model_id : nil

          StateGraph::Thinking.build(
            text: text,
            signature: signature,
            provider: msg_provider,
            model: extract_producing_model(raw_message) || msg_model || request.model,
            raw_blocks: raw_blocks
          )
        end

        def build_replay_usage_entries(chat, thinking, request)
          return nil unless thinking.provider && ruby_llm_chat?(chat)

          entry_class = ruby_llm_usage_entry_class
          return nil unless entry_class

          [
            entry_class.new(
              operation: :chat,
              provider: thinking.provider,
              model: thinking.model || request.model,
              status: :succeeded
            )
          ]
        end

        def ruby_llm_chat?(chat)
          return false unless Object.const_defined?(:RubyLLM)

          ruby_llm_mod = Object.const_get(:RubyLLM)
          return false unless ruby_llm_mod.const_defined?(:Chat)

          chat.is_a?(ruby_llm_mod.const_get(:Chat))
        end

        def ruby_llm_usage_entry_class
          return nil unless Object.const_defined?(:RubyLLM)

          ruby_llm_mod = Object.const_get(:RubyLLM)
          return nil unless ruby_llm_mod.const_defined?(:Accounting)

          accounting_mod = ruby_llm_mod.const_get(:Accounting)
          return nil unless accounting_mod.const_defined?(:Usage)

          usage_mod = accounting_mod.const_get(:Usage)
          return nil unless usage_mod.const_defined?(:Entry)

          usage_mod.const_get(:Entry)
        end

        def extract_producing_model(raw_message)
          return nil unless raw_message.respond_to?(:ruby_llm_usage_entries)

          entries = raw_message.ruby_llm_usage_entries
          return nil unless entries.is_a?(Array)

          succeeded = entries.reverse.find { |entry| entry.respond_to?(:succeeded?) && entry.succeeded? }
          succeeded.respond_to?(:model) ? succeeded.model : nil
        end

        def extract_thinking_field(raw_thinking, field)
          return nil if raw_thinking.nil?
          return raw_thinking[field] if raw_thinking.is_a?(Hash)
          return raw_thinking.public_send(field) if raw_thinking.respond_to?(field)

          nil
        end
      end
    end
  end
end
