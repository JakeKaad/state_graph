require "spec_helper"

RSpec.describe StateGraph::Node do
  let(:context) { StateGraph::Context.new(step_number: 1, node_name: :step) }

  it "validates name and handler on initialization" do
    expect { described_class.new(name: "", handler: ->(s) { s }) }.to raise_error(StateGraph::ConfigurationError, /Node name/)
    expect { described_class.new(name: 123, handler: ->(s) { s }) }.to raise_error(StateGraph::ConfigurationError, /Node name/)
    expect { described_class.new(name: StateGraph::FINISH, handler: ->(s) { s }) }.to raise_error(StateGraph::ConfigurationError, /FINISH/)
    expect { described_class.new(name: :step, handler: "not_callable") }.to raise_error(StateGraph::ConfigurationError, /respond to #call/)
  end

  it "freezes itself, detects context support, and invokes the handler accordingly" do
    plain = described_class.new(name: :plain, handler: ->(state) { state + 1 })
    aware = described_class.new(name: :aware, handler: ->(state, context:) { [ state, context.step_number ] })

    expect([ plain.frozen?, plain.accepts_context?, aware.accepts_context? ]).to eq([ true, false, true ])
    expect(plain.call(1, context: context)).to eq(2)
    expect(aware.call(1, context: context)).to eq([ 1, 1 ])
  end

  it "supports value equality and coercion with key consistency check" do
    handler = ->(s) { s }
    node = described_class.new(name: :start, handler: handler)

    expect(node).to eq(described_class.new(name: :start, handler: handler))
    expect(described_class.coerce(:start, handler)).to eq(node)
    expect(described_class.coerce(:start, node)).to equal(node)
    expect { described_class.coerce(:other, node) }.to raise_error(StateGraph::ConfigurationError, /does not match Node#name/)
  end
end
