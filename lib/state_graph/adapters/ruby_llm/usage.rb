module StateGraph
  module Adapters
    class RubyLLM < Base
      # RubyLLM token usage codec normalizing RubyLLM::Tokens into StateGraph::Usage.
      class Usage < Adapters::Usage
        private

        def decode_usage(raw_message, request:)
          tokens = raw_message.tokens
          return nil if tokens.nil?

          {
            input_tokens: tokens.input.to_i,
            output_tokens: tokens.output.to_i,
            cache_read_tokens: tokens.cache_read.to_i,
            cache_write_tokens: tokens.cache_write.to_i
          }
        end
      end
    end
  end
end
