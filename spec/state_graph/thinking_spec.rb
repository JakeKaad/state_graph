require "spec_helper"

RSpec.describe StateGraph::Thinking do
  it "returns nil from .build when text, signature, and raw_blocks are blank" do
    expect(described_class.build).to be_nil
    expect(described_class.build(text: "", signature: "", provider: "anthropic")).to be_nil
  end

  it "builds an immutable value object preserving empty text when signature is present" do
    thinking = described_class.build(text: "", signature: "sig-123", provider: :anthropic, raw_blocks: { "anthropic" => [] })

    expect([ thinking.text, thinking.signature, thinking.provider ]).to eq([ "", "sig-123", "anthropic" ])
    expect(thinking.raw_blocks).to be_frozen
  end

  it "coerces nil, Thinking, and string/symbol-keyed Hashes via .coerce" do
    original = described_class.new(text: "step", signature: "enc", provider: "openai", model: "gpt-5")
    from_hash = described_class.coerce({ "text" => "plan", "signature" => "s1", provider: :gemini })

    expect(described_class.coerce(nil)).to be_nil
    expect(described_class.coerce(original)).to equal(original)
    expect(from_hash.to_h).to eq({ text: "plan", signature: "s1", provider: "gemini" })
  end

  it "redacts signature in #inspect while preserving #signature and #to_h" do
    thinking = described_class.new(text: "reason", signature: "secret-blob", provider: "anthropic")

    expect(thinking.inspect).to include("[REDACTED]")
    expect(thinking.inspect).not_to include("secret-blob")
    expect(thinking.signature).to eq("secret-blob")
    expect(thinking.to_h[:signature]).to eq("secret-blob")
  end

  it "accepts and deep-freezes Array raw_blocks for OpenRouter reasoning replay" do
    blocks = [ { "type" => "reasoning.text", "text" => "plan" } ]
    thinking = described_class.new(text: "plan", raw_blocks: blocks)

    expect([ thinking.raw_blocks.frozen?, thinking.raw_blocks.first.frozen? ]).to eq([ true, true ])
    expect(blocks.first.frozen?).to be(false)
  end

  it "rejects invalid raw_blocks and unsupported .coerce values" do
    expect { described_class.new(text: "hi", raw_blocks: "bad") }.to raise_error(ArgumentError, /Hash, Array, or nil/)
    expect { described_class.coerce("not-a-hash") }.to raise_error(ArgumentError, /Thinking/)
  end
end
