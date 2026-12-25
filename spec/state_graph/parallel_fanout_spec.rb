require "spec_helper"

RSpec.describe "StateGraph parallel fan-out" do # rubocop:disable RSpec/DescribeClass
  def build_barrier_worker(arrived_ref, mutex, cv, target_count)
    lambda do |state|
      mutex.synchronize do
        arrived_ref[0] += 1
        arrived_ref[0] >= target_count ? cv.broadcast : cv.wait(mutex, 2.0)
      end
      { arrived: arrived_ref[0], items: [ state[:id] ] }
    end
  end

  def build_send_graph(worker, count:, next_node: StateGraph::FINISH, reducers: { items: StateGraph::Reducer::APPEND }, max_steps: 20)
    nodes = { split: ->(s) { s }, worker: worker }
    edges = { split: ->(_s) { Array.new(count) { |i| StateGraph::Send.new(:worker, { i: i }) } }, worker: next_node }
    if next_node != StateGraph::FINISH
      nodes[next_node] = ->(s) { s }
      edges[next_node] = StateGraph::FINISH
    end
    StateGraph::Graph.new(entry: :split, nodes: nodes, edges: edges, reducers: reducers, max_steps: max_steps)
  end

  def build_peak_tracker
    mutex = Mutex.new
    state = { in_flight: 0, peak: 0 }
    worker = lambda do |s|
      mutex.synchronize do
        state[:in_flight] += 1
        state[:peak] = state[:in_flight] if state[:in_flight] > state[:peak]
      end
      sleep(0.02)
      mutex.synchronize { state[:in_flight] -= 1 }
      { items: [ s[:i] ] }
    end
    [ worker, state ]
  end

  it "executes static Array fan-out converging on a shared join node exactly once" do
    join_calls = 0
    join = ->(s) { join_calls += 1; s.merge(joined: s[:left] && s[:right]) } # rubocop:disable Style/Semicolon
    nodes = { start: ->(s) { s }, left: ->(s) { s.merge(left: true) }, right: ->(s) { s.merge(right: true) }, join: join }
    edges = { start: [ :left, :right ], left: :join, right: :join, join: StateGraph::FINISH }
    result = StateGraph::Runner.new(graph: StateGraph::Graph.new(entry: :start, nodes: nodes, edges: edges)).call({})

    expect([ join_calls, result.state, result.trace.size ]).to eq([ 1, { left: true, right: true, joined: true }, 4 ])
  end

  it "runs dynamic Send map-reduce with both 1 and N items identically" do
    nodes = { split: ->(s) { s }, worker: ->(s) { { results: [ s[:item].upcase ] } }, join: ->(s) { s } }
    router = ->(s) { s[:items].map { |item| StateGraph::Send.new(:worker, { item: item }) } }
    edges = { split: router, worker: :join, join: StateGraph::FINISH }
    graph = StateGraph::Graph.new(entry: :split, nodes: nodes, edges: edges, reducers: { results: StateGraph::Reducer::APPEND })
    runner = StateGraph::Runner.new(graph: graph, max_concurrency: 4)

    expect(runner.call({ items: %w[a], results: [] }).state[:results]).to eq(%w[A])
    expect(runner.call({ items: %w[a b c], results: [] }).state[:results]).to eq(%w[A B C])
  end

  it "runs branches concurrently with true overlap across threads" do
    arrived = [ 0 ]
    worker = build_barrier_worker(arrived, Mutex.new, ConditionVariable.new, 2)
    sends = [ StateGraph::Send.new(:worker, { id: :a }), StateGraph::Send.new(:worker, { id: :b }) ]
    reducers = { arrived: StateGraph::Reducer::REPLACE, items: StateGraph::Reducer::APPEND }
    graph = StateGraph::Graph.new(
      entry: :split,
      nodes: { split: ->(s) { s }, worker: worker },
      edges: { split: ->(_s) { sends }, worker: StateGraph::FINISH },
      reducers: reducers
    )
    result = StateGraph::Runner.new(graph: graph, max_concurrency: 2).call({ arrived: 0, items: [] })

    expect([ result.state[:arrived], result.state[:items] ]).to eq([ 2, [ :a, :b ] ])
  end

  it "caps concurrent executions to max_concurrency and runs sequentially when 1" do
    worker, tracker = build_peak_tracker
    graph = build_send_graph(worker, count: 6)

    StateGraph::Runner.new(graph: graph, max_concurrency: 2).call({ items: [] })
    capped_peak = tracker[:peak]
    tracker[:peak] = 0
    StateGraph::Runner.new(graph: graph, max_concurrency: 1).call({ items: [] })

    expect(capped_peak).to be <= 2
    expect(tracker[:peak]).to eq(1)
  end

  it "reduces outputs in dispatch order regardless of branch completion timing" do
    worker = lambda do |s|
      sleep(0.08) if s[:i] == 0
      { items: [ s[:i] ] }
    end
    result = StateGraph::Runner.new(graph: build_send_graph(worker, count: 4), max_concurrency: 4).call({ items: [] })

    expect(result.state[:items]).to eq([ 0, 1, 2, 3 ])
  end

  it "counts one superstep as a single step against max_steps" do
    graph = build_send_graph(->(s) { { items: [ s[:i] ] } }, count: 5, next_node: :join, max_steps: 3)
    result = StateGraph::Runner.new(graph: graph).call({ items: [] })

    expect(result.completed?).to be(true)
    expect(result.state[:items]).to eq([ 0, 1, 2, 3, 4 ])
  end

  it "preserves sibling Usage and original #cause when a parallel branch fails" do
    worker = lambda do |s|
      raise "branch boom" if s[:i] == 1

      StateGraph::StepOutput.new(
        state: { items: [ s[:i] ] },
        metadata: { usage: StateGraph::Usage.new(input_tokens: 10, output_tokens: 5) }
      )
    end
    result = StateGraph::Runner.new(graph: build_send_graph(worker, count: 2), max_concurrency: 2)
                                .call({ items: [] }, raise_on_error: false)

    expect(result.failed?).to be(true)
    expect(result.error).to be_a(StateGraph::NodeExecutionError)
    expect(result.error.cause.message).to eq("branch boom")
    expect(result.total_usage.total_tokens).to eq(15)
  end

  it "rejects StateGraph.interrupt inside parallel fan-out branches" do
    graph = StateGraph::Graph.new(
      entry: :split,
      nodes: { split: ->(s) { s }, a: ->(_s) { StateGraph.interrupt("nope") }, b: ->(s) { s } },
      edges: { split: [ :a, :b ], a: StateGraph::FINISH, b: StateGraph::FINISH }
    )

    expect { StateGraph::Runner.new(graph: graph).call({}) }
      .to raise_error(StateGraph::NodeExecutionError, /not supported inside parallel fan-out/)
  end

  it "wraps invalid dynamic fan-out router outputs in RoutingError" do
    bad_graph = lambda do |ret|
      StateGraph::Graph.new(
        entry: :split,
        nodes: { split: ->(s) { s }, a: ->(s) { s } },
        edges: { split: { target: ->(_s) { ret }, targets: [ :a, StateGraph::FINISH ] }, a: StateGraph::FINISH }
      )
    end

    expect { StateGraph::Runner.new(graph: bad_graph.call([])).call({}) }.to raise_error(StateGraph::RoutingError)
    expect { StateGraph::Runner.new(graph: bad_graph.call([ :a, StateGraph::FINISH ])).call({}) }
      .to raise_error(StateGraph::RoutingError)
    expect { StateGraph::Runner.new(graph: bad_graph.call(StateGraph::Send.new(:ghost, {}))).call({}) }
      .to raise_error(StateGraph::RoutingError)
  end

  it "persists and resumes fan-out pending_targets across JsonSerializer round-trip" do
    serializer = StateGraph::Checkpointers::JsonSerializer.new
    fail_once = true
    worker = ->(s) { fail_once ? (fail_once = false; raise "transient") : { items: [ s[:i] ] } } # rubocop:disable Style/Semicolon
    checkpointer = StateGraph::Checkpointers::MemorySaver.new
    runner = StateGraph::Runner.new(graph: build_send_graph(worker, count: 2), checkpointer: checkpointer, max_concurrency: 1)

    expect { runner.call({ items: [] }, thread_id: "fan-1") }.to raise_error(StateGraph::NodeExecutionError)
    saved = checkpointer.latest(thread_id: "fan-1")
    reloaded = saved.with(metadata: serializer.load(serializer.dump(saved.metadata)))

    expect(reloaded.pending_targets.map(&:node_name)).to eq([ :worker, :worker ])
    expect(runner.call(thread_id: "fan-1").state[:items]).to eq([ 0, 1 ])
  end

  it "notifies observers strictly on the caller thread" do
    observed_threads = []
    graph = build_send_graph(->(s) { { items: [ s[:i] ] } }, count: 3)
    runner = StateGraph::Runner.new(graph: graph, observers: ->(_step) { observed_threads << Thread.current }, max_concurrency: 3)

    runner.call({ items: [] })

    expect(observed_threads.uniq).to eq([ Thread.current ])
  end

  it "exports static Array fan-out edges as solid arrows in Mermaid" do
    noop = ->(s) { s }
    graph = StateGraph::Graph.new(entry: :split, nodes: { split: noop, a: noop, b: noop }, edges: { split: [ :a, :b ] })

    expect(graph.to_mermaid).to include("split --> a", "split --> b")
  end

  it "keeps Context#streaming? false under #call and true under #stream in threaded branches" do
    mutex = Mutex.new
    seen = []
    worker = lambda do |s, context:|
      mutex.synchronize { seen << context.streaming? }
      { items: [ s[:i] ] }
    end
    runner = StateGraph::Runner.new(graph: build_send_graph(worker, count: 2), max_concurrency: 2)

    runner.call({ items: [] })
    call_flags = seen.dup
    seen.clear
    runner.stream({ items: [] }).to_a

    expect([ call_flags, seen ]).to eq([ [ false, false ], [ true, true ] ])
  end

  it "returns ReducerError with nil cause and preserves sibling Usage on direct conflict" do
    worker = lambda do |s|
      StateGraph::StepOutput.new(
        state: { x: s[:i] },
        metadata: { usage: StateGraph::Usage.new(input_tokens: 10, output_tokens: 5) }
      )
    end
    runner = StateGraph::Runner.new(graph: build_send_graph(worker, count: 2, reducers: {}), max_concurrency: 2)
    result = runner.call({ x: 0 }, raise_on_error: false)

    expect([ result.failed?, result.error.class, result.error.cause ]).to eq([ true, StateGraph::ReducerError, nil ])
    expect([ result.error.conflict.key, result.total_usage.total_tokens ]).to eq([ :x, 30 ])
  end

  it "preserves ArgumentError #cause when a custom on_conflict hook raises during Runner#call" do
    hook = ->(_conflict) { raise ArgumentError, "boom hook" }
    reducers = StateGraph::Reducer.new({}, on_conflict: hook)
    runner = StateGraph::Runner.new(graph: build_send_graph(->(s) { { x: s[:i] } }, count: 2, reducers: reducers))
    result = runner.call({ x: 0 }, raise_on_error: false)

    expect(result.error).to be_a(StateGraph::ReducerError)
    expect(result.error.cause).to be_a(ArgumentError)
    expect(result.error.cause.message).to eq("boom hook")
  end

  it "joins worker threads cleanly on Enumerator#take(1) during parallel fan-out" do
    baseline = Thread.list.size
    worker = lambda do |s, context:|
      context.emit_token("tick")
      sleep(0.05)
      { items: [ s[:i] ] }
    end
    runner = StateGraph::Runner.new(graph: build_send_graph(worker, count: 4), max_concurrency: 4)

    expect(runner.stream({ items: [] }).take(1).size).to eq(1)
    expect(Thread.list.size).to eq(baseline)
  end

  it "runs cascading multi-stage fan-out and invokes the shared join node once" do
    visit = ->(name) { ->(s) { s.merge(visits: s[:visits] + [ name ]) } }
    nodes = %i[split a b c d join].to_h { |name| [ name, visit.call(name) ] }
    edges = { split: [ :a, :b ], a: [ :c, :d ], b: :d, c: :join, d: :join, join: StateGraph::FINISH }
    graph = StateGraph::Graph.new(entry: :split, nodes: nodes, edges: edges, reducers: { visits: StateGraph::Reducer::APPEND })
    result = StateGraph::Runner.new(graph: graph).call({ visits: [] })

    expect(result.completed?).to be(true)
    expect(result.state[:visits].count(:join)).to eq(1)
    expect(result.state[:visits]).to include(:split, :a, :b, :c, :d, :join)
  end

  it "validates Send targets against Hash targets: path_map destinations" do
    make_graph = lambda do |dest|
      edges = {
        split: { target: ->(_s) { [ StateGraph::Send.new(dest, { i: 0 }) ] }, targets: { go: :worker } },
        worker: StateGraph::FINISH
      }
      nodes = { split: ->(s) { s }, worker: ->(s) { { items: [ s[:i] ] } }, other: ->(s) { s } }
      StateGraph::Graph.new(entry: :split, nodes: nodes, edges: edges, reducers: { items: StateGraph::Reducer::APPEND })
    end

    expect(StateGraph::Runner.new(graph: make_graph.call(:worker)).call({ items: [] }).state[:items]).to eq([ 0 ])
    expect { StateGraph::Runner.new(graph: make_graph.call(:other)).call({ items: [] }) }
      .to raise_error(StateGraph::RoutingError, /undeclared target/)
  end
end
