require "json"

module StateGraph
  # Immutable normalized reasoning/thinking metadata captured across LLM providers.
  # Preserves opaque signatures (Anthropic, OpenAI Responses, Gemini) for multi-turn replay
  # while redacting signature contents in #inspect output.
  Thinking = Data.define(:text, :signature, :provider, :model, :raw_blocks)

  class Thinking
    def self.build(text: nil, signature: nil, provider: nil, model: nil, raw_blocks: nil)
      candidate = new(text: text, signature: signature, provider: provider, model: model, raw_blocks: raw_blocks)
      return nil if candidate.text.nil? && candidate.signature.nil? && candidate.raw_blocks.nil?

      candidate
    end

    def self.coerce(value)
      case value
      when nil then nil
      when self then value
      when Hash
        attrs = Collection.symbolize_keys(value)
        build(
          text: attrs[:text],
          signature: attrs[:signature],
          provider: attrs[:provider],
          model: attrs[:model],
          raw_blocks: attrs[:raw_blocks]
        )
      else
        raise ArgumentError, "Thinking must be a StateGraph::Thinking, Hash, or nil (got #{value.class})"
      end
    end

    def initialize(text: nil, signature: nil, provider: nil, model: nil, raw_blocks: nil)
      signature = normalize_signature(signature)
      raw_blocks = normalize_raw_blocks(raw_blocks)
      text = normalize_text(text, signature, raw_blocks)
      provider = normalize_label(provider)
      model = normalize_label(model)
      super
    end

    def to_h
      {
        text: text,
        signature: signature,
        provider: provider,
        model: model,
        raw_blocks: raw_blocks
      }.compact
    end

    def self.from_h(hash, decoder: nil)
      attrs = Collection.symbolize_keys(hash)
      decode_fn = decoder || ->(value) { JsonCodec.decode(value) }
      new(
        text: attrs[:text],
        signature: attrs[:signature],
        provider: attrs[:provider],
        model: attrs[:model],
        raw_blocks: decode_fn.call(attrs[:raw_blocks])
      )
    end

    def as_json(_options = nil, encoder: nil, **_kwargs)
      encode_fn = encoder || ->(value) { JsonCodec.encode(value) }
      {
        "__sg_type__" => "Thinking",
        "text" => text,
        "signature" => signature,
        "provider" => provider,
        "model" => model,
        "raw_blocks" => encode_fn.call(raw_blocks)
      }
    end

    def to_json(*args)
      args.empty? ? JSON.generate(as_json) : JSON.generate(as_json, args[0])
    end

    def inspect
      fields = members.map do |member|
        value = member == :signature && !signature.nil? ? "[REDACTED]" : public_send(member).inspect
        "#{member}=#{value}"
      end
      "#<data #{self.class.name} #{fields.join(', ')}>"
    end

    private

    def normalize_signature(value)
      return nil if value.nil?

      text = value.to_s
      return nil if text.empty?

      text.frozen? ? text : text.dup.freeze
    end

    def normalize_text(value, signature, raw_blocks)
      return nil if value.nil?

      text = value.is_a?(String) ? value : value.to_s
      return nil if text.empty? && signature.nil? && raw_blocks.nil?

      text.frozen? ? text : text.dup.freeze
    end

    def normalize_raw_blocks(value)
      return nil if value.nil?
      return Collection.deep_freeze(value) if value.is_a?(Hash) || value.is_a?(Array)

      raise ArgumentError, "Thinking raw_blocks must be a Hash, Array, or nil (got #{value.class})"
    end

    def normalize_label(value)
      return nil if value.nil?

      text = value.to_s
      return nil if text.empty?

      text.frozen? ? text : text.dup.freeze
    end
  end
end
