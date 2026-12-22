require "spec_helper"

RSpec.describe StateGraph::Entry do
  it "validates node_name on initialization and freezes itself" do
    expect { described_class.new(node_name: "") }.to raise_error(StateGraph::ConfigurationError, /Entry node_name/)
    expect { described_class.new(node_name: 42) }.to raise_error(StateGraph::ConfigurationError, /Entry node_name/)
    expect { described_class.new(node_name: StateGraph::FINISH) }.to raise_error(StateGraph::ConfigurationError, /FINISH/)

    entry = described_class.new(node_name: "start")
    expect([ entry.frozen?, entry.node_name.frozen? ]).to eq([ true, true ])
  end

  it "validates membership against a nodes map" do
    entry = described_class.new(node_name: :start)

    expect { entry.validate_against!({ start: instance_double(StateGraph::Node) }) }.not_to raise_error
    expect { entry.validate_against!({ other: instance_double(StateGraph::Node) }) }
      .to raise_error(StateGraph::ConfigurationError, /Entry node/)
  end

  it "supports value equality and coercion" do
    entry = described_class.new(node_name: :start)

    expect(entry).to eq(described_class.new(node_name: :start))
    expect(described_class.coerce(:start)).to eq(entry)
    expect(described_class.coerce(entry)).to equal(entry)
  end
end
