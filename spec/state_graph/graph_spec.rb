require "spec_helper"

RSpec.describe StateGraph::Graph do
  let(:noop_node) { ->(state) { state } }

  it "validates entry, nodes, edges, and max_steps on initialization" do
    expect do
      described_class.new(entry: :missing, nodes: { start: noop_node })
    end.to raise_error(StateGraph::ConfigurationError, /Entry node/)

    expect do
      described_class.new(entry: :start, nodes: { start: "not_callable" })
    end.to raise_error(StateGraph::ConfigurationError, /respond to #call/)

    expect do
      described_class.new(entry: :start, nodes: { start: noop_node }, edges: { start: :unknown })
    end.to raise_error(StateGraph::ConfigurationError, /Edge target/)

    expect do
      described_class.new(entry: :start, nodes: { start: noop_node }, max_steps: 0)
    end.to raise_error(StateGraph::ConfigurationError, /max_steps/)
  end

  it "defaults to FINISH when no outgoing edge is declared" do
    graph = described_class.new(entry: :start, nodes: { start: noop_node })

    expect(graph.next_node_for(:start, {})).to eq(StateGraph::FINISH)
  end

  it "evaluates callable conditional edges and rejects unknown dynamic targets" do
    router = ->(state) { state[:done] ? StateGraph::FINISH : :retry }
    graph = described_class.new(
      entry: :start,
      nodes: { start: noop_node, retry: noop_node },
      edges: { start: router }
    )

    expect(graph.next_node_for(:start, { done: false })).to eq(:retry)
    expect(graph.next_node_for(:start, { done: true })).to eq(StateGraph::FINISH)

    bad_graph = described_class.new(
      entry: :start,
      nodes: { start: noop_node },
      edges: { start: ->(_state) { :ghost } }
    )

    expect { bad_graph.next_node_for(:start, {}) }.to raise_error(StateGraph::ConfigurationError, /unknown target/)
  end

  it "accepts and exposes Entry, Node, and Edge POROs" do
    entry = StateGraph::Entry.new(node_name: :start)
    start_node = StateGraph::Node.new(name: :start, handler: noop_node)
    finish_edge = StateGraph::Edge.new(source: :start, target: StateGraph::FINISH)

    graph = described_class.new(entry: entry, nodes: [ start_node ], edges: [ finish_edge ])

    expect(graph.entry).to eq(entry)
    expect(graph.node_for(:start)).to eq(start_node)
    expect(graph.nodes).to eq({ start: start_node })
    expect(graph.edges).to eq({ start: finish_edge })
  end

  it "rejects duplicate POROs, non-PORO list entries, and Hash key mismatches" do
    start_node = StateGraph::Node.new(name: :start, handler: noop_node)
    finish_edge = StateGraph::Edge.new(source: :start, target: StateGraph::FINISH)

    expect { described_class.new(entry: :start, nodes: [ start_node, start_node ]) }
      .to raise_error(StateGraph::ConfigurationError, /Duplicate node/)
    expect { described_class.new(entry: :start, nodes: [ :bad ]) }
      .to raise_error(StateGraph::ConfigurationError, /StateGraph::Node/)
    expect { described_class.new(entry: :start, nodes: [ start_node ], edges: [ finish_edge, finish_edge ]) }
      .to raise_error(StateGraph::ConfigurationError, /Duplicate edge/)
    expect { described_class.new(entry: :start, nodes: { wrong: start_node }) }
      .to raise_error(StateGraph::ConfigurationError, /does not match Node#name/)
  end

  it "forwards optional context to conditional edges via next_node_for" do
    context = StateGraph::Context.new(step_number: 3, node_name: :start)
    graph = described_class.new(
      entry: :start,
      nodes: { start: noop_node, retry: noop_node },
      edges: { start: ->(_state, context:) { context.step_number >= 3 ? StateGraph::FINISH : :retry } }
    )

    expect(graph.next_node_for(:start, {}, context: context)).to eq(StateGraph::FINISH)
  end

  it "validates declared conditional targets at Graph.new" do
    router = ->(_state) { :next_step }

    expect do
      described_class.new(entry: :start, nodes: { start: noop_node }, edges: { start: { target: router, targets: [ :ghost ] } })
    end.to raise_error(StateGraph::ConfigurationError, /Declared edge target/)

    expect do
      described_class.new(
        entry: :start,
        nodes: { start: noop_node },
        edges: [ StateGraph::Edge.new(source: :start, target: router, targets: { ok: :ghost }) ]
      )
    end.to raise_error(StateGraph::ConfigurationError, /Declared edge target/)
  end

  it "exports static, implicit FINISH, and labeled conditional edges via to_mermaid" do
    graph = described_class.new(
      entry: :draft,
      nodes: { draft: noop_node, review: noop_node, publish: noop_node },
      edges: {
        draft: :review,
        review: { target: ->(_s) { :approved }, targets: { approved: :publish, done: StateGraph::FINISH } }
      }
    )

    expect(graph.to_mermaid).to eq(
      [
        "flowchart TD", '  __start__(["START"])', '  draft["draft"]', '  review["review"]', '  publish["publish"]',
        '  __finish__(["FINISH"])', "  __start__ --> draft", "  draft --> review",
        '  review -.->|"approved"| publish', '  review -.->|"done"| __finish__', "  publish --> __finish__"
      ].join("\n")
    )
  end

  it "exports Array targets and undeclared conditional edges in Mermaid" do
    graph = described_class.new(
      entry: :route,
      nodes: { route: noop_node, branch: noop_node },
      edges: {
        route: { target: ->(_s) { :branch }, targets: [ :branch, StateGraph::FINISH ] },
        branch: ->(_s) { StateGraph::FINISH }
      }
    )

    mermaid = graph.to_mermaid(direction: "LR")

    expect(mermaid).to include("flowchart LR")
    expect(mermaid).to include('route -.->|"conditional"| branch')
    expect(mermaid).to include('route -.->|"conditional"| __finish__')
    expect(mermaid).to include('branch -.->|"conditional"| dynamic_branch(["?"])')
  end

  it "escapes reserved keywords, special characters, and colliding node IDs in Mermaid" do
    graph = described_class.new(
      entry: :end,
      nodes: { :end => noop_node, "a b" => noop_node, "a-b" => noop_node, 'q"|x' => noop_node },
      edges: { :end => "a b", "a b" => "a-b", "a-b" => 'q"|x' }
    )

    mermaid = graph.to_mermaid

    expect(mermaid).to include('node_end["end"]')
    expect(mermaid).to include('a_b["a b"]')
    expect(mermaid).to include('a_b_2["a-b"]')
    expect(mermaid).to include('q__x["q&quot;&#124;x"]')
  end

  it "rejects invalid Mermaid directions" do
    graph = described_class.new(entry: :start, nodes: { start: noop_node })

    expect { graph.to_mermaid(direction: "SIDEWAYS") }
      .to raise_error(StateGraph::ConfigurationError, /Mermaid direction/)
  end

  it "escapes angle brackets, renders self-loops, validates graph, and keeps MermaidExporter#call idempotent" do
    graph = described_class.new(
      entry: "<draft>",
      nodes: { "<draft>" => noop_node, check: noop_node },
      edges: { "<draft>" => { target: ->(_s) { :retry }, targets: { "score >= 80" => :check, retry: "<draft>" } }, check: ->(_s) { StateGraph::FINISH } }
    )
    exporter = StateGraph::MermaidExporter.new(graph)
    first = exporter.call

    expect([ first == exporter.call, first.include?('_draft_["&lt;draft&gt;"]'),
             first.include?('_draft_ -.->|"score &gt;= 80"| check'), first.include?('_draft_ -.->|"retry"| _draft_') ])
      .to eq([ true, true, true, true ])
    expect { StateGraph::MermaidExporter.new(:not_a_graph) }
      .to raise_error(StateGraph::ConfigurationError, /StateGraph::Graph/)
  end

  it "coerces reducers: and rejects invalid reducer specifications" do
    default_graph = described_class.new(entry: :start, nodes: { start: noop_node })
    hash_graph = described_class.new(entry: :start, nodes: { start: noop_node }, reducers: { items: StateGraph::Reducer::APPEND })
    callable_graph = described_class.new(entry: :start, nodes: { start: noop_node }, reducers: ->(b, _o) { b })

    expect(default_graph.reducer).to be_a(StateGraph::Reducer)
    expect(hash_graph.reducer.fields[:items]).to eq(StateGraph::Reducer::APPEND)
    expect(callable_graph.reducer.merge).to respond_to(:call)
    expect { described_class.new(entry: :start, nodes: { start: noop_node }, reducers: 123) }
      .to raise_error(StateGraph::ConfigurationError, /reducers/)
  end
end
