require "spec_helper"

RSpec.describe StateGraph::Reducer do
  let(:counter_data) { Data.define(:count, :items, :meta) }

  def branch(index, node_name, input, output)
    StateGraph::Reducer::Branch.new(branch_index: index, node_name: node_name, input: input, output: output)
  end

  it "supports built-in REPLACE, APPEND, and MERGE combinators" do
    reducer = described_class.new({
      a: described_class::REPLACE,
      items: described_class::APPEND,
      meta: described_class::MERGE
    })
    base = { a: 1, items: [ :x ], meta: { k1: 1 } }
    branches = [
      branch(0, :n1, base, base.merge(a: 2, items: [ :x, :y ], meta: { k1: 1, k2: 2 })),
      branch(1, :n2, base, base.merge(a: 3, items: [ :x, :z ], meta: { k1: 1, k3: 3 }))
    ]

    result = reducer.call(base, branches, step_number: 2)

    expect(result).to eq({ a: 3, items: [ :x, :y, :z ], meta: { k1: 1, k2: 2, k3: 3 } })
  end

  it "raises ReducerError when MERGE receives non-Hash values" do
    reducer = described_class.new({ meta: described_class::MERGE })
    base = { meta: { a: 1 } }
    branches = [ branch(0, :n1, base, { meta: "not_a_hash" }) ]

    expect { reducer.call(base, branches) }.to raise_error(StateGraph::ReducerError, /MERGE requires Hash/)
  end

  it "merges disjoint Hash writes cleanly with no reducers configured" do
    reducer = described_class.new
    base = { a: 0, b: 0 }
    branches = [
      branch(0, :left, base, base.merge(a: 1)),
      branch(1, :right, base, base.merge(b: 2))
    ]

    expect(reducer.call(base, branches)).to eq({ a: 1, b: 2 })
  end

  it "raises ReducerError on un-reduced concurrent writes even when values match" do
    reducer = described_class.new
    base = { x: 0 }
    branches = [
      branch(0, :left, base, { x: 42 }),
      branch(1, :right, base, { x: 42 })
    ]

    expect { reducer.call(base, branches, step_number: 3) }.to raise_error(StateGraph::ReducerError) do |error|
      expect(error.message).to include(":left", ":right", ":x", "step 3")
      expect(error.conflict.writes.map(&:node_name)).to eq([ :left, :right ])
      expect(error.conflict.base_value).to eq(0)
    end
  end

  it "supports LAST_WRITE_WINS and FIRST_WRITE_WINS built-in conflict policies" do
    base = { x: 0 }
    branches = [ branch(0, :first, base, { x: 1 }), branch(1, :second, base, { x: 2 }) ]

    last = described_class.new({}, on_conflict: described_class::LAST_WRITE_WINS)
    first = described_class.new({}, on_conflict: described_class::FIRST_WRITE_WINS)

    expect(last.call(base, branches)[:x]).to eq(2)
    expect(first.call(base, branches)[:x]).to eq(1)
  end

  it "supports custom on_conflict hooks including preferring a node and returning base_value" do
    base = { x: 10 }
    branches = [ branch(0, :worker, base, { x: 1 }), branch(1, :planner, base, { x: 2 }) ]
    prefer_planner = ->(conflict) { conflict.writes.find { |w| w.node_name == :planner }.value }
    keep_base = ->(conflict) { conflict.base_value }

    expect(described_class.new({}, on_conflict: prefer_planner).call(base, branches)[:x]).to eq(2)
    expect(described_class.new({}, on_conflict: keep_base).call(base, branches)[:x]).to eq(10)
  end

  it "wraps custom on_conflict errors in ReducerError preserving #cause" do
    failing_hook = ->(_conflict) { raise ArgumentError, "bad rule" }
    reducer = described_class.new({}, on_conflict: failing_hook)
    base = { x: 0 }
    branches = [ branch(0, :a, base, { x: 1 }), branch(1, :b, base, { x: 2 }) ]

    expect { reducer.call(base, branches, step_number: 4) }.to raise_error(StateGraph::ReducerError) do |error|
      expect(error.cause).to be_a(ArgumentError)
      expect(error.cause.message).to eq("bad rule")
      expect(error.conflict.key).to eq(:x)
    end
  end

  it "never invokes on_conflict for fields with a configured reducer" do
    called = false
    hook = lambda do |_conflict|
      called = true
      :unexpected
    end
    reducer = described_class.new({ items: described_class::APPEND }, on_conflict: hook)
    base = { items: [] }
    branches = [ branch(0, :a, base, { items: [ 1 ] }), branch(1, :b, base, { items: [ 2 ] }) ]

    expect(reducer.call(base, branches)).to eq({ items: [ 1, 2 ] })
    expect(called).to be(false)
  end

  it "rejects non-callable on_conflict and invalid options at Graph.new" do
    noop = ->(state) { state }

    expect do
      StateGraph::Graph.new(entry: :a, nodes: { a: noop }, reducers: described_class.new({}, on_conflict: :invalid))
    end.to raise_error(StateGraph::ConfigurationError, /on_conflict/)

    expect { described_class.new({ a: described_class::APPEND }, merge: ->(b, _o) { b }) }
      .to raise_error(StateGraph::ConfigurationError, /Cannot combine/)
  end

  it "appends StateGraph::State message suffixes and reduces data fields" do
    m0 = StateGraph::Message.user("hi")
    m1 = StateGraph::Message.assistant("from a")
    m2 = StateGraph::Message.assistant("from b")
    base = StateGraph::State.new(messages: [ m0 ], data: { tags: [ :base ] })
    branches = [
      branch(0, :a, base, base.append_messages(m1).merge_data(tags: [ :base, :t1 ])),
      branch(1, :b, base, base.append_messages(m2).merge_data(tags: [ :base, :t2 ]))
    ]

    result = described_class.new({ tags: described_class::APPEND }).call(base, branches)

    expect(result.messages).to eq([ m0, m1, m2 ])
    expect(result.data[:tags]).to eq([ :base, :t1, :t2 ])
  end

  it "raises ReducerError when a branch rewrites StateGraph::State message history without a reducer" do
    base = StateGraph::State.new(messages: [ StateGraph::Message.user("original") ])
    rewritten = StateGraph::State.new(messages: [ StateGraph::Message.user("replaced") ])

    expect { described_class.new.call(base, [ branch(0, :a, base, rewritten) ]) }
      .to raise_error(StateGraph::ReducerError, /rewrote message history/)
  end

  it "merges Data.define state with partial Hash Send outputs and rejects unknown members" do
    base = counter_data.new(count: 1, items: [ :a ], meta: {})
    reducer = described_class.new({ items: described_class::APPEND })
    ok_branches = [
      branch(0, :w, { id: 1 }, { items: [ :b ] }),
      branch(1, :w, { id: 2 }, { count: 2, items: [ :c ] })
    ]

    expect(reducer.call(base, ok_branches)).to eq(counter_data.new(count: 2, items: [ :a, :b, :c ], meta: {}))
    expect { reducer.call(base, [ branch(0, :w, { id: 1 }, { bogus: 1 }) ]) }
      .to raise_error(StateGraph::ReducerError, /Unknown field :bogus/)
  end

  it "supports whole-state callable reducers via coerce and merge:" do
    merge_fn = ->(base, outputs) { { total: base[:total] + outputs.sum { |o| o[:n] } } }
    reducer = described_class.coerce(merge_fn)
    base = { total: 10 }
    branches = [ branch(0, :a, base, { n: 2 }), branch(1, :b, base, { n: 5 }) ]

    expect(reducer.call(base, branches)).to eq({ total: 17 })
  end

  it "passes full Array values to REPLACE and custom reducers while APPEND still strips input prefix" do
    base = { items: [ 1, 2 ] }
    grown = [ branch(0, :a, base, { items: [ 1, 2, 4 ] }) ]
    two_grown = [ branch(0, :a, base, { items: [ 1, 2, 3 ] }), branch(1, :b, base, { items: [ 1, 2, 4 ] }) ]
    custom = ->(_cur, upd) { upd }

    expect(described_class.new({ items: described_class::REPLACE }).call(base, grown)[:items]).to eq([ 1, 2, 4 ])
    expect(described_class.new({ items: custom }).call(base, grown)[:items]).to eq([ 1, 2, 4 ])
    expect(described_class.new({ items: described_class::APPEND }).call(base, two_grown)[:items]).to eq([ 1, 2, 3, 4 ])
  end

  it "normalizes mixed Symbol/String keys and String-keyed reducers on State bases" do
    base = StateGraph::State.new(data: { items: [] })
    branches = [
      branch(0, :a, { id: 1 }, { items: [ 1 ] }),
      branch(1, :b, { id: 2 }, { "items" => [ 2 ] })
    ]

    result = described_class.new({ "items" => described_class::APPEND }).call(base, branches)

    expect(result.data[:items]).to eq([ 1, 2 ])
    expect { described_class.new.call(base, branches) }.to raise_error(StateGraph::ReducerError, /:items/)
  end

  it "detects conflicts across mixed Symbol/String keys on Data.define bases" do
    base = counter_data.new(count: 0, items: [], meta: {})
    branches = [
      branch(0, :a, { id: 1 }, { count: 1 }),
      branch(1, :b, { id: 2 }, { "count" => 2 })
    ]

    expect { described_class.new.call(base, branches) }.to raise_error(StateGraph::ReducerError, /:count/)
  end
end
