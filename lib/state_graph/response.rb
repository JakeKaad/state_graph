require "json"

module StateGraph
  # Immutable token consumption metrics returned by an adapter.
  Usage = Data.define(:input_tokens, :output_tokens, :cache_read_tokens, :cache_write_tokens)

  class Usage
    def initialize(input_tokens: 0, output_tokens: 0, cache_read_tokens: 0, cache_write_tokens: 0)
      input_tokens = input_tokens.to_i
      output_tokens = output_tokens.to_i
      cache_read_tokens = cache_read_tokens.to_i
      cache_write_tokens = cache_write_tokens.to_i
      super
    end

    def total_tokens
      input_tokens + output_tokens
    end

    def +(other)
      return self if other.nil?

      self.class.new(
        input_tokens: input_tokens + other.input_tokens,
        output_tokens: output_tokens + other.output_tokens,
        cache_read_tokens: cache_read_tokens + other.cache_read_tokens,
        cache_write_tokens: cache_write_tokens + other.cache_write_tokens
      )
    end

    def self.from_h(hash, decoder: nil)
      attrs = Collection.symbolize_keys(hash)
      new(
        input_tokens: attrs.fetch(:input_tokens, 0),
        output_tokens: attrs.fetch(:output_tokens, 0),
        cache_read_tokens: attrs.fetch(:cache_read_tokens, 0),
        cache_write_tokens: attrs.fetch(:cache_write_tokens, 0)
      )
    end

    def as_json(_options = nil, encoder: nil, **_kwargs)
      {
        "__sg_type__" => "Usage",
        "input_tokens" => input_tokens,
        "output_tokens" => output_tokens,
        "cache_read_tokens" => cache_read_tokens,
        "cache_write_tokens" => cache_write_tokens
      }
    end

    def to_json(*args)
      args.empty? ? JSON.generate(as_json) : JSON.generate(as_json, args[0])
    end
  end

  # Immutable provider-agnostic LLM response returned from Adapters::Base#complete.
  Response = Data.define(
    :content,
    :parsed,
    :model,
    :usage,
    :duration_ms,
    :raw,
    :finish_reason,
    :provider,
    :tool_calls,
    :thinking
  )

  class Response
    def initialize(
      content:,
      parsed: nil,
      model: nil,
      usage: Usage.new,
      duration_ms: 0,
      raw: nil,
      finish_reason: nil,
      provider: nil,
      tool_calls: [],
      thinking: nil
    )
      content = content.to_s
      model = model&.to_s
      usage = usage || Usage.new
      duration_ms = duration_ms.to_i
      finish_reason = finish_reason&.to_sym
      provider = provider&.to_s
      tool_calls = ToolCall.normalize_list!(tool_calls)
      thinking = Thinking.coerce(thinking)
      super
    end

    def tool_calls?
      !tool_calls.empty?
    end

    def to_message
      Message.assistant(content, tool_calls: tool_calls, thinking: thinking)
    end
  end
end
