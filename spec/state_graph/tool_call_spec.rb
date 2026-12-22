require "spec_helper"

RSpec.describe StateGraph::ToolCall do
  it "constructs a frozen immutable ToolCall with deep-frozen arguments and metadata" do
    call = described_class.new(id: "c1", name: "weather", arguments: { "nested" => [ "Tokyo" ] }, metadata: { thought_signature: "sig" })

    expect([ call.id, call.name, call.arguments ]).to eq([ "c1", "weather", { "nested" => [ "Tokyo" ] } ])
    expect([ call.arguments.frozen?, call.arguments["nested"].frozen?, call.metadata.frozen? ]).to eq([ true, true, true ])
  end

  it "coerces ToolCall instances and symbol/string-keyed Hashes" do
    existing = described_class.new(id: "c1", name: "lookup")
    from_hash = described_class.coerce({ "id" => "c2", "name" => "calc", "arguments" => { "x" => 2 } })

    expect(described_class.coerce(existing)).to equal(existing)
    expect([ from_hash.id, from_hash.name, from_hash.arguments ]).to eq([ "c2", "calc", { "x" => 2 } ])
    expect(from_hash.metadata).to eq({})
  end

  it "rejects blank id or name and non-Hash arguments or metadata" do
    expect { described_class.new(id: "  ", name: "ok") }.to raise_error(ArgumentError, /id/)
    expect { described_class.new(id: "c1", name: "") }.to raise_error(ArgumentError, /name/)
    expect { described_class.new(id: "c1", name: "ok", arguments: "bad") }.to raise_error(ArgumentError, /arguments/)
    expect { described_class.new(id: "c1", name: "ok", metadata: []) }.to raise_error(ArgumentError, /metadata/)
  end

  it "rejects unsupported types in .coerce" do
    expect { described_class.coerce(123) }.to raise_error(ArgumentError, /ToolCall/)
  end
end
