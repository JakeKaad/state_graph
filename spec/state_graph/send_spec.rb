require "spec_helper"

RSpec.describe StateGraph::Send do
  it "supports keyword, positional, and bracket construction with deep-frozen state" do
    payload = { item: +"alpha", nested: [ +"one" ] }
    by_kw = described_class.new(node_name: :worker, state: payload)
    by_pos = described_class.new(:worker, payload)
    by_bracket = described_class[:worker, payload]

    expect([ by_kw == by_pos, by_pos == by_bracket ]).to eq([ true, true ])
    expect(by_kw.state.frozen?).to be(true)
    expect(by_kw.state[:item].frozen?).to be(true)
    expect(by_kw.state[:nested].first.frozen?).to be(true)
  end

  it "validates node_name and freezes mutable String node names" do
    string_send = described_class.new(node_name: +"worker", state: { id: 1 })

    expect(string_send.node_name.frozen?).to be(true)
    expect { described_class.new(node_name: "", state: {}) }.to raise_error(StateGraph::ConfigurationError, /Send node_name/)
    expect { described_class.new(node_name: StateGraph::FINISH, state: {}) }
      .to raise_error(StateGraph::ConfigurationError, /FINISH/)
    expect { described_class.new(node_name: 123, state: {}) }.to raise_error(StateGraph::ConfigurationError, /Send node_name/)
  end

  it "round-trips Symbol and String node_name values through JsonSerializer" do
    serializer = StateGraph::Checkpointers::JsonSerializer.new
    sym_send = described_class.new(node_name: :worker, state: { count: 2 })
    str_send = described_class.new(node_name: "worker", state: { count: 3 })

    decoded_sym = serializer.load(serializer.dump(sym_send))
    decoded_str = serializer.load(serializer.dump(str_send))

    expect([ decoded_sym.node_name, decoded_sym.state ]).to eq([ :worker, { count: 2 } ])
    expect([ decoded_str.node_name, decoded_str.state ]).to eq([ "worker", { count: 3 } ])
  end

  it "round-trips via as_json, to_json, and from_h" do
    original = described_class.new(node_name: "worker", state: { "k" => "v" })
    parsed = JSON.parse(original.to_json)

    expect(parsed["__sg_type__"]).to eq("Send")
    expect(described_class.from_h(parsed)).to eq(original)
  end
end
