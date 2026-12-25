require "spec_helper"

RSpec.describe "StateGraph streaming" do # rubocop:disable RSpec/DescribeClass
  def build_fan_out_stream_graph(worker, reducers: { out: StateGraph::Reducer::APPEND }, count: 3)
    StateGraph::Graph.new(
      entry: :split,
      nodes: { split: ->(s) { s }, worker: worker },
      edges: { split: ->(_s) { Array.new(count) { |i| StateGraph::Send.new(:worker, { id: i }) } }, worker: StateGraph::FINISH },
      reducers: reducers
    )
  end

  it "returns a lazy Enumerator without executing nodes until iterated" do
    executed = []
    first = ->(s) { executed << :first; s.merge(n: s[:n] + 1) } # rubocop:disable Style/Semicolon
    second = ->(s) { executed << :second; s.merge(n: s[:n] + 10) } # rubocop:disable Style/Semicolon
    graph = StateGraph::Graph.new(entry: :first, nodes: { first: first, second: second }, edges: { first: :second })
    enum = StateGraph::Runner.new(graph: graph).stream({ n: 0 })

    expect([ enum.is_a?(Enumerator), executed ]).to eq([ true, [] ])
    expect([ enum.take(1).first.step_update?, executed ]).to eq([ true, [ :first ] ])
  end

  it "executes inline and returns RunResult in block form matching #call" do
    graph = StateGraph::Graph.new(
      entry: :a,
      nodes: { a: ->(s) { s.merge(v: s[:v] + 1) }, b: ->(s) { s.merge(v: s[:v] * 2) } },
      edges: { a: :b, b: StateGraph::FINISH }
    )
    runner = StateGraph::Runner.new(graph: graph)
    events = []
    result = runner.stream({ v: 3 }) { |event| events << event }
    call_result = runner.call({ v: 3 })

    expect([ result.status, result.state, result.trace.map(&:node_name) ])
      .to eq([ call_result.status, call_result.state, call_result.trace.map(&:node_name) ])
    expect(events.map(&:type)).to eq([ :step_update, :step_update, :run_complete ])
    expect(events.last.result).to eq(result)
  end

  it "emits :token events via Context#emit_token and is a no-op under #call" do
    seen_streaming = []
    node = lambda do |state, context:|
      seen_streaming << context.streaming?
      context.emit_token("hel")
      context.emit_token("lo")
      state.merge(text: "hello")
    end
    runner = StateGraph::Runner.new(graph: StateGraph::Graph.new(entry: :say, nodes: { say: node }))
    call_result = runner.call({})
    events = runner.stream({}).to_a

    expect(call_result.state[:text]).to eq("hello")
    expect(seen_streaming).to eq([ false, true ])
    expect(events.select(&:token?).map(&:chunk)).to eq([ "hel", "lo" ])
  end

  it "drains :token events from threaded fan-out branches without FiberError and emits :fan_in" do
    worker = lambda do |s, context:|
      context.emit_token("#{s[:id]}-1")
      sleep(0.01)
      context.emit_token("#{s[:id]}-2")
      { out: [ s[:id] ] }
    end
    runner = StateGraph::Runner.new(graph: build_fan_out_stream_graph(worker), max_concurrency: 3)
    events = runner.stream({ out: [] }).to_a

    expect(events.select(&:token?).map(&:chunk)).to contain_exactly("0-1", "0-2", "1-1", "1-2", "2-1", "2-2")
    expect(events.select(&:fan_in?).size).to eq(1)
    expect(events.last.result.state[:out]).to eq([ 0, 1, 2 ])
  end

  it "emits :interrupt and :run_complete and supports stream_resume" do
    review = lambda do |state, context:|
      StateGraph.interrupt("approve?") unless context.resumed?
      state.merge(approved: context.resume_value)
    end
    graph = StateGraph::Graph.new(entry: :review, nodes: { review: review })
    runner = StateGraph::Runner.new(graph: graph, checkpointer: StateGraph::Checkpointers::MemorySaver.new)
    pause_events = runner.stream({}, thread_id: "t-1").to_a
    resume_events = runner.stream_resume(thread_id: "t-1", input: true).to_a

    expect(pause_events.map(&:type)).to eq([ :interrupt, :run_complete ])
    expect(pause_events.first.data[:payload]).to eq("approve?")
    expect(resume_events.map(&:type)).to eq([ :step_update, :run_complete ])
    expect(resume_events.last.result.state).to eq({ approved: true })
  end

  it "emits :error when raising or returning failed RunResult with raise_on_error: false" do
    graph = StateGraph::Graph.new(entry: :boom, nodes: { boom: ->(_s) { raise "kaboom" } })
    runner = StateGraph::Runner.new(graph: graph)
    raised_events = []

    expect { runner.stream({}) { |event| raised_events << event } }.to raise_error(StateGraph::NodeExecutionError)
    expect(raised_events.map(&:type)).to eq([ :error ])

    soft_events = runner.stream({}, raise_on_error: false).to_a
    expect(soft_events.map(&:type)).to eq([ :error, :run_complete ])
    expect(soft_events.last.result.failed?).to be(true)
  end

  it "validates checkpoint_id/thread_id options eagerly before enumeration" do
    graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(s) { s } })
    runner = StateGraph::Runner.new(graph: graph, checkpointer: StateGraph::Checkpointers::MemorySaver.new)

    expect { runner.stream({}, checkpoint_id: "cp-1") }
      .to raise_error(StateGraph::ConfigurationError, /checkpoint_id requires thread_id/)
  end

  it "joins worker threads cleanly when breaking early out of a parallel stream" do
    baseline_threads = Thread.list.size
    worker = lambda do |_s, context:|
      context.emit_token("tick")
      sleep(0.05)
      { out: [ 1 ] }
    end
    runner = StateGraph::Runner.new(graph: build_fan_out_stream_graph(worker, count: 4), max_concurrency: 4)

    runner.stream({ out: [] }) { |event| break if event.token? }

    expect(Thread.list.size).to eq(baseline_threads)
  end
end
