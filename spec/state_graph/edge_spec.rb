require "spec_helper"

RSpec.describe StateGraph::Edge do
  let(:nodes) { { start: instance_double(StateGraph::Node), next_step: instance_double(StateGraph::Node) } }

  it "validates source and target on initialization" do
    expect { described_class.new(source: "", target: :next_step) }.to raise_error(StateGraph::ConfigurationError, /Edge source/)
    expect { described_class.new(source: StateGraph::FINISH, target: :next_step) }.to raise_error(StateGraph::ConfigurationError, /FINISH/)
    expect { described_class.new(source: :start, target: 123) }.to raise_error(StateGraph::ConfigurationError, /Edge target/)
    expect { described_class.new(source: :start, target: "  ") }.to raise_error(StateGraph::ConfigurationError, /Edge target/)
  end

  it "validates static and conditional edges against a nodes map" do
    expect { described_class.new(source: :ghost, target: :next_step).validate_against!(nodes) }
      .to raise_error(StateGraph::ConfigurationError, /Edge source/)
    expect { described_class.new(source: :start, target: :ghost).validate_against!(nodes) }
      .to raise_error(StateGraph::ConfigurationError, /Edge target/)

    expect { described_class.new(source: :start, target: StateGraph::FINISH).validate_against!(nodes) }.not_to raise_error
    expect { described_class.new(source: :start, target: ->(_s) { :next_step }).validate_against!(nodes) }.not_to raise_error
  end

  it "resolves static, FINISH, and conditional targets and rejects unknown dynamic targets" do
    static_edge = described_class.new(source: :start, target: :next_step)
    finish_edge = described_class.new(source: :start, target: StateGraph::FINISH)
    conditional_edge = described_class.new(source: :start, target: ->(s) { s[:ok] ? :next_step : :ghost })

    expect([ static_edge.conditional?, conditional_edge.conditional? ]).to eq([ false, true ])
    expect(static_edge.resolve({}, nodes: nodes)).to eq(:next_step)
    expect(finish_edge.resolve({}, nodes: nodes)).to eq(StateGraph::FINISH)
    expect { conditional_edge.resolve({ ok: false }, nodes: nodes) }
      .to raise_error(StateGraph::ConfigurationError, /unknown target/)
  end

  it "supports value equality and coercion with source consistency check" do
    edge = described_class.new(source: :start, target: :next_step)

    expect(edge).to eq(described_class.new(source: :start, target: :next_step))
    expect(described_class.coerce(:start, :next_step)).to eq(edge)
    expect(described_class.coerce(:start, edge)).to equal(edge)
    expect { described_class.coerce(:other, edge) }.to raise_error(StateGraph::ConfigurationError, /does not match Edge#source/)
  end

  it "passes optional context to conditional edges accepting context: while supporting 1-arg callables" do
    context = StateGraph::Context.new(step_number: 2, node_name: :start, metadata: { force_finish: true })
    context_edge = described_class.new(
      source: :start,
      target: ->(_state, context:) { context.metadata[:force_finish] ? StateGraph::FINISH : :next_step }
    )
    plain_edge = described_class.new(source: :start, target: ->(_state) { :next_step })

    expect(context_edge.resolve({}, nodes: nodes, context: context)).to eq(StateGraph::FINISH)
    expect(plain_edge.resolve({}, nodes: nodes, context: context)).to eq(:next_step)
  end

  it "validates declared Array targets against nodes and rejects undeclared runtime targets" do
    extra_nodes = nodes.merge(other: instance_double(StateGraph::Node))
    edge = described_class.new(source: :start, target: ->(s) { s[:to] }, targets: [ :next_step, StateGraph::FINISH ])

    expect { edge.validate_against!(extra_nodes) }.not_to raise_error
    expect(edge.resolve({ to: :next_step }, nodes: extra_nodes)).to eq(:next_step)
    expect(edge.resolve({ to: StateGraph::FINISH }, nodes: extra_nodes)).to eq(StateGraph::FINISH)
    expect { edge.resolve({ to: :other }, nodes: extra_nodes) }
      .to raise_error(StateGraph::ConfigurationError, /undeclared target/)
  end

  it "rejects declared Array targets referencing unknown nodes" do
    edge = described_class.new(source: :start, target: ->(_s) { :ghost }, targets: [ :ghost ])

    expect { edge.validate_against!(nodes) }
      .to raise_error(StateGraph::ConfigurationError, /Declared edge target/)
  end

  it "validates Hash path_map targets and enforces strict key-only resolution" do
    extra_nodes = nodes.merge(other: instance_double(StateGraph::Node))
    edge = described_class.new(
      source: :start,
      target: ->(s) { s[:route] },
      targets: { approved: :next_step, rejected: StateGraph::FINISH }
    )

    expect { edge.validate_against!(extra_nodes) }.not_to raise_error
    expect(edge.resolve({ route: :approved }, nodes: extra_nodes)).to eq(:next_step)
    expect(edge.resolve({ route: :rejected }, nodes: extra_nodes)).to eq(StateGraph::FINISH)
    expect { edge.resolve({ route: :next_step }, nodes: extra_nodes) }
      .to raise_error(StateGraph::ConfigurationError, /undeclared target/)
  end

  it "rejects unknown Hash target nodes, invalid target entries, and freezes String declarations" do
    router = ->(_s) { :next_step }
    bad_hash_edge = described_class.new(source: :start, target: router, targets: { ok: :ghost })
    string_edge = described_class.new(source: :start, target: router, targets: { +"ok" => +"next_step" })

    expect { bad_hash_edge.validate_against!(nodes) }.to raise_error(StateGraph::ConfigurationError, /Declared edge target/)
    expect { described_class.new(source: :start, target: router, targets: [ router ]) }
      .to raise_error(StateGraph::ConfigurationError, /Declared edge target/)
    expect { described_class.new(source: :start, target: router, targets: [ 123 ]) }
      .to raise_error(StateGraph::ConfigurationError, /Declared edge target/)
    expect([ string_edge.targets.frozen?, string_edge.targets.keys.first.frozen?, string_edge.targets.values.first.frozen? ])
      .to eq([ true, true, true ])
  end

  it "rejects invalid targets declarations on initialization" do
    router = ->(_s) { :next_step }

    expect { described_class.new(source: :start, target: :next_step, targets: [ :next_step ]) }
      .to raise_error(StateGraph::ConfigurationError, /conditional edges/)
    expect { described_class.new(source: :start, target: router, targets: []) }
      .to raise_error(StateGraph::ConfigurationError, /non-empty Array or Hash/)
    expect { described_class.new(source: :start, target: router, targets: :next_step) }
      .to raise_error(StateGraph::ConfigurationError, /non-empty Array or Hash/)
    expect { described_class.new(source: :start, target: router, targets: { StateGraph::FINISH => :next_step }) }
      .to raise_error(StateGraph::ConfigurationError, /Edge target label/)
  end

  it "supports Hash shorthand coercion and includes targets in equality and hash" do
    router = ->(_s) { :next_step }
    edge = described_class.coerce(:start, { target: router, targets: [ :next_step ] })
    same_edge = described_class.new(source: :start, target: router, targets: [ :next_step ])
    other_edge = described_class.new(source: :start, target: router, targets: [ StateGraph::FINISH ])

    expect([ edge == same_edge, edge.hash == same_edge.hash, edge == other_edge ]).to eq([ true, true, false ])
    expect { described_class.coerce(:start, { target: router, extra: true }) }
      .to raise_error(StateGraph::ConfigurationError, /Unknown Edge options/)
    expect { described_class.coerce(:start, { targets: [ :next_step ] }) }
      .to raise_error(StateGraph::ConfigurationError, /must include :target/)
  end

  it "validates and resolves static Array fan-out edges and rejects empty or FINISH arrays" do
    extra_nodes = nodes.merge(other: instance_double(StateGraph::Node))
    edge = described_class.new(source: :start, target: [ :next_step, :other, :next_step ])

    expect(edge.fan_out?).to be(true)
    expect(edge.resolve({}, nodes: extra_nodes)).to eq([ :next_step, :other ])
    expect { described_class.new(source: :start, target: []) }.to raise_error(StateGraph::ConfigurationError, /non-empty/)
    expect { described_class.new(source: :start, target: [ :next_step, StateGraph::FINISH ]) }
      .to raise_error(StateGraph::ConfigurationError, /FINISH/)
  end

  it "rejects unknown nodes when resolving a static Array fan-out edge directly" do
    edge = described_class.new(source: :start, target: [ :next_step, :ghost ])

    expect { edge.resolve({}, nodes: nodes) }.to raise_error(StateGraph::ConfigurationError, /unknown target/)
  end
end
