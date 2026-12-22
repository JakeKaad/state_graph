require "spec_helper"
RSpec.describe StateGraph::Collection do
  it "wraps values without coercing hashes into pairs" do
    expect(described_class.wrap(nil)).to eq([])
    expect(described_class.wrap([ 1 ])).to eq([ 1 ])
    expect(described_class.wrap({ a: 1 })).to eq([ { a: 1 } ])
  end

  it "keeps a single Hash response intact in the Scripted adapter" do
    adapter = StateGraph::Adapters::Scripted.new(responses: { channel: "email" })
    request = StateGraph::Request.new(model: "m", messages: [])

    expect(adapter.complete(request).parsed).to eq({ channel: "email" })
  end

  it "normalizes Hash keys to Symbols via .symbolize_keys and rejects non-Hash inputs" do
    expect(described_class.symbolize_keys({ "name" => "a", count: 2 })).to eq({ name: "a", count: 2 })
    expect { described_class.symbolize_keys([ "bad" ]) }.to raise_error(ArgumentError, /Expected a Hash/)
  end

  it "deep-freezes nested Hashes, Arrays, and Strings without altering non-container objects" do
    fn = ->(x) { x }
    input = { "nested" => [ +"mutable" ], handler: fn, count: 1 }
    frozen = described_class.deep_freeze(input)

    expect([ frozen.frozen?, frozen["nested"].frozen?, frozen["nested"].first.frozen? ]).to eq([ true, true, true ])
    expect([ input["nested"].frozen?, frozen[:handler] ]).to eq([ false, fn ])
  end
end
