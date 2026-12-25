require "spec_helper"

RSpec.describe StateGraph::Frontier do
  it "normalizes nil, FINISH, single keys, and Send directives" do
    send_task = StateGraph::Send.new(:worker, { id: 1 })

    expect(described_class.normalize(nil)).to eq([])
    expect(described_class.normalize(StateGraph::FINISH)).to eq([])
    expect(described_class.normalize(:step)).to eq([ :step ])
    expect(described_class.normalize(send_task)).to eq([ send_task ])
  end

  it "drops nil and FINISH, deduplicates bare keys in order, and keeps duplicate Sends" do
    first_send = StateGraph::Send.new(:worker, { id: 1 })
    second_send = StateGraph::Send.new(:worker, { id: 2 })
    result = described_class.normalize([ nil, :a, StateGraph::FINISH, :b, :a, first_send, second_send ])

    expect(result).to eq([ :a, :b, first_send, second_send ])
    expect(result.frozen?).to be(true)
  end

  it "merges nested target lists and inspects single_node? and node_name_for" do
    send_task = StateGraph::Send.new(:worker, { id: 1 })

    expect(described_class.merge([ [ :a, :b ], :b, StateGraph::FINISH, send_task ])).to eq([ :a, :b, send_task ])
    expect(described_class.single_node?([ :a ])).to be(true)
    expect(described_class.single_node?([ send_task ])).to be(false)
    expect([ described_class.node_name_for(:a), described_class.node_name_for(send_task) ]).to eq([ :a, :worker ])
  end
end
