require "spec_helper"

RSpec.describe StateGraph::Runner do
  let(:memory_saver) { StateGraph::Checkpointers::MemorySaver.new }

  let(:review_graph) do
    draft = ->(state) { StateGraph::StepOutput.new(state: state.merge(draft: "hi #{state[:topic]}"), metadata: { usage: StateGraph::Usage.new(input_tokens: 12, output_tokens: 8) }) }
    review = lambda do |state, context:|
      StateGraph.interrupt(draft: state[:draft]) unless context.resumed?
      state.merge(approved: context.resume_value, seen_payload: context.interrupt_payload)
    end
    StateGraph::Graph.new(entry: :draft, nodes: { draft: draft, review: review, done: ->(s) { s.merge(finished: true) } }, edges: { draft: :review, review: :done })
  end

  it "pauses with status :interrupted, persists a checkpoint, notifies observers, and preserves prior usage" do
    observed = []
    runner = described_class.new(graph: review_graph, checkpointer: memory_saver, observers: ->(step) { observed << step })
    paused = runner.call({ topic: "v0.2.0" }, thread_id: "t1")
    cp = runner.history(thread_id: "t1").last

    expect([ paused.interrupted?, paused.completed?, paused.failed?, paused.interrupt_payload ]).to eq([ true, false, false, { draft: "hi v0.2.0" } ])
    expect([ observed.map(&:status), observed.last.error_class, paused.total_usage ]).to eq([ [ :completed, :interrupted ], nil, StateGraph::Usage.new(input_tokens: 12, output_tokens: 8) ])
    expect([ paused.checkpoint_id, cp.interrupted?, cp.next_node ]).to eq([ cp.checkpoint_id, true, :review ])
  end

  it "resumes from the interrupted node with resumed?, resume_value, and interrupt_payload populated" do
    runner = described_class.new(graph: review_graph, checkpointer: memory_saver)
    paused = runner.call({ topic: "v0.2.0" }, thread_id: "t1")
    resumed = runner.resume(thread_id: "t1", input: { ok: true })
    history = runner.history(thread_id: "t1")

    expect([ resumed.completed?, resumed.state[:approved], resumed.state[:seen_payload] ]).to eq([ true, { ok: true }, { draft: "hi v0.2.0" } ])
    expect(resumed.state[:finished]).to be(true)
    expect(history[2].parent_id).to eq(paused.checkpoint_id)
  end

  it "supports falsy resume inputs (false and nil) without re-interrupting" do
    runner = described_class.new(graph: review_graph, checkpointer: memory_saver)
    runner.call({ topic: "falsy" }, thread_id: "t_false")
    res_false = runner.resume(thread_id: "t_false", input: false)
    runner.call({ topic: "nil" }, thread_id: "t_nil")
    res_nil = runner.resume(thread_id: "t_nil")

    expect([ res_false.completed?, res_false.state[:approved] ]).to eq([ true, false ])
    expect([ res_nil.completed?, res_nil.state[:approved] ]).to eq([ true, nil ])
  end

  it "resets resume context before downstream nodes so multi-interrupt graphs isolate each gate" do
    gate_a = ->(s, context:) { context.resumed? ? s.merge(a: context.resume_value) : StateGraph.interrupt(:gate_a) }
    gate_b = ->(s, context:) { context.resumed? ? s.merge(b: context.resume_value) : StateGraph.interrupt(:gate_b) }
    graph = StateGraph::Graph.new(entry: :a, nodes: { a: gate_a, b: gate_b }, edges: { a: :b })
    runner = described_class.new(graph: graph, checkpointer: memory_saver)

    first = runner.call({}, thread_id: "t1")
    second = runner.resume(thread_id: "t1", input: "A")
    done = runner.resume(thread_id: "t1", input: "B")

    expect([ first.interrupt_payload, second.interrupt_payload ]).to eq([ :gate_a, :gate_b ])
    expect([ done.completed?, done.state ]).to eq([ true, { a: "A", b: "B" } ])
  end

  it "supports entry-node interrupts (parent_id: nil) and re-interrupting inside the same node" do
    entry = lambda do |state, context:|
      StateGraph.interrupt(:initial) unless context.resumed?
      StateGraph.interrupt(:retry) if context.resume_value == :bad
      state.merge(val: context.resume_value)
    end
    runner = described_class.new(graph: StateGraph::Graph.new(entry: :entry, nodes: { entry: entry }), checkpointer: memory_saver)

    p1 = runner.call({}, thread_id: "t1")
    p2 = runner.resume(thread_id: "t1", input: :bad)
    done = runner.resume(thread_id: "t1", input: :good)

    expect([ runner.history(thread_id: "t1").first.parent_id, p1.interrupt_payload, p2.interrupt_payload ]).to eq([ nil, :initial, :retry ])
    expect([ done.completed?, done.state ]).to eq([ true, { val: :good } ])
  end

  it "lets tools inside ToolNode interrupt the graph even when handle_tool_errors is true" do
    risky_tool = StateGraph::Tool.new(name: "refund") { |args, context:| context.resumed? ? { refunded: context.resume_value } : StateGraph.interrupt(amount: args["amount"]) }
    adapter = StateGraph::Adapters::Scripted.new(responses: [
      StateGraph::Response.new(content: "", tool_calls: [ StateGraph::ToolCall.new(id: "c1", name: "refund", arguments: { "amount" => 500 }) ]),
      StateGraph::Response.new(content: "Done")
    ])
    graph = StateGraph::Graph.new(
      entry: :agent,
      nodes: { agent: StateGraph::Agent.new(adapter: adapter, model: "m", tools: [ risky_tool ]), tools: StateGraph::ToolNode.new(tools: [ risky_tool ]) },
      edges: { agent: { target: StateGraph::ToolsCondition, targets: [ :tools, StateGraph::FINISH ] }, tools: :agent }
    )
    runner = described_class.new(graph: graph, checkpointer: memory_saver)
    paused = runner.call(StateGraph::State.new(messages: [ StateGraph::Message.user("refund") ]), thread_id: "t1")
    done = runner.resume(thread_id: "t1", input: true)

    expect([ paused.interrupted?, paused.interrupt_payload, done.completed?, done.state.last_message.content ]).to eq([ true, { amount: 500 }, true, "Done" ])
  end

  it "unwinds around_step ensure blocks cleanly and works without a checkpointer" do
    events = []
    hook = lambda do |_ctx, _s, &step|
      events << :before
      step.call
      events << :after
    ensure
      events << :ensure
    end
    graph = StateGraph::Graph.new(entry: :g, nodes: { g: ->(_s) { StateGraph.interrupt(:stop) } })
    paused = described_class.new(graph: graph, around_step: hook).call({})

    expect([ paused.interrupted?, paused.interrupt_payload, paused.checkpoint_id ]).to eq([ true, :stop, nil ])
    expect(events).to eq([ :before, :ensure ])
  end

  it "accepts matching checkpoint_id on resume and rejects stale or unknown checkpoint_id" do
    runner = described_class.new(graph: review_graph, checkpointer: memory_saver)
    paused = runner.call({ topic: "v0.2.0" }, thread_id: "t1")

    expect { runner.resume(thread_id: "t1", checkpoint_id: "unknown") }.to raise_error(StateGraph::CheckpointNotFoundError)
    resumed = runner.resume(thread_id: "t1", checkpoint_id: paused.checkpoint_id, input: true)
    expect(resumed).to be_completed
    expect { runner.resume(thread_id: "t1", checkpoint_id: paused.checkpoint_id) }.to raise_error(StateGraph::CheckpointConflictError)
    expect { runner.resume(thread_id: "missing", checkpoint_id: "c1") }.to raise_error(StateGraph::CheckpointNotFoundError)
  end

  it "rejects Runner#call on interrupted threads and invalid Runner#resume targets" do
    plain_runner = described_class.new(graph: review_graph)
    cp_runner = described_class.new(graph: review_graph, checkpointer: memory_saver)
    cp_runner.call({ topic: "v0.2.0" }, thread_id: "t1")

    expect { plain_runner.resume(thread_id: "t1") }.to raise_error(StateGraph::ConfigurationError, /checkpointer/)
    expect { cp_runner.call(thread_id: "t1") }.to raise_error(StateGraph::CheckpointError, /Runner#resume/)
    expect { cp_runner.resume(thread_id: "empty") }.to raise_error(StateGraph::CheckpointError, /no checkpoints/)
    failed = cp_runner.resume(thread_id: "empty", raise_on_error: false)
    expect([ failed.failed?, failed.error.class ]).to eq([ true, StateGraph::CheckpointError ])
  end

  it "rejects resuming a non-interrupted or finished checkpoint and raises on concurrent double-resume" do
    interfered = false
    racing_node = lambda do |state, context:|
      StateGraph.interrupt(:ask) unless context.resumed?
      unless interfered
        interfered = true
        memory_saver.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "winner", node_name: :n, next_node: StateGraph::FINISH, state: {}))
      end
      state
    end
    runner = described_class.new(graph: StateGraph::Graph.new(entry: :n, nodes: { n: racing_node }), checkpointer: memory_saver)
    runner.call({}, thread_id: "t1")

    expect { runner.resume(thread_id: "t1", input: :go) }.to raise_error(StateGraph::CheckpointConflictError)
    expect { runner.resume(thread_id: "t1", input: :go) }.to raise_error(StateGraph::CheckpointError, /not interrupted/)
  end

  it "leaves the interrupted checkpoint at head if the resumed node fails so resume can retry" do
    fail_once = true
    flaky = lambda do |state, context:|
      StateGraph.interrupt(:ask) unless context.resumed?
      raise "transient" if fail_once

      state.merge(val: context.resume_value)
    end
    runner = described_class.new(graph: StateGraph::Graph.new(entry: :n, nodes: { n: flaky }), checkpointer: memory_saver)
    runner.call({}, thread_id: "t1")
    failed = runner.resume(thread_id: "t1", input: 42, raise_on_error: false)
    fail_once = false
    retried = runner.resume(thread_id: "t1", input: 42)

    expect([ failed.failed?, retried.completed?, retried.state ]).to eq([ true, true, { val: 42 } ])
  end

  it "preserves prior completed-step usage telemetry when checkpointer save fails during interrupt" do
    usage = StateGraph::Usage.new(input_tokens: 10, output_tokens: 5)
    graph = StateGraph::Graph.new(
      entry: :billable,
      nodes: { billable: ->(s) { StateGraph::StepOutput.new(state: s, metadata: { usage: usage }) }, gate: ->(_s) { StateGraph.interrupt(:ask) } },
      edges: { billable: :gate }
    )
    failing_saver = Class.new(StateGraph::Checkpointers::Base) do
      def write_checkpoint(cp) = cp.interrupted? ? raise(IOError, "disk full") : cp
      def read_latest(thread_id:) = nil
      def read_checkpoint(thread_id:, checkpoint_id:) = nil
      def read_history(thread_id:, limit:) = []
    end.new
    result = described_class.new(graph: graph, checkpointer: failing_saver).call({}, thread_id: "t1", raise_on_error: false)

    expect([ result.error.class, result.error.cause.class, result.error.total_usage ]).to eq([ StateGraph::CheckpointError, IOError, usage ])
  end

  it "isolates multi-tool HITL interrupts and caches already-completed sibling tool calls" do
    writes = 0
    log_tool = StateGraph::Tool.new(name: "log") { |args| writes += 1; { logged: args["id"] } }
    refund_tool = StateGraph::Tool.new(name: "refund") { |args, context:| context.resumed? ? { refunded: args["amount"] } : StateGraph.interrupt(amount: args["amount"]) }
    calls = [ StateGraph::ToolCall.new(id: "c1", name: "log", arguments: { "id" => 1 }), StateGraph::ToolCall.new(id: "c2", name: "refund", arguments: { "amount" => 5 }), StateGraph::ToolCall.new(id: "c3", name: "refund", arguments: { "amount" => 50_000 }) ]
    adapter = StateGraph::Adapters::Scripted.new(responses: [ StateGraph::Response.new(content: "", tool_calls: calls), StateGraph::Response.new(content: "All done") ])
    graph = StateGraph::Graph.new(entry: :agent, nodes: { agent: StateGraph::Agent.new(adapter: adapter, model: "m", tools: [ log_tool, refund_tool ]), tools: StateGraph::ToolNode.new(tools: [ log_tool, refund_tool ]) }, edges: { agent: { target: StateGraph::ToolsCondition, targets: [ :tools, StateGraph::FINISH ] }, tools: :agent })
    runner = described_class.new(graph: graph, checkpointer: memory_saver)

    p1 = runner.call(StateGraph::State.new(messages: [ StateGraph::Message.user("go") ]), thread_id: "t1")
    p2 = runner.resume(thread_id: "t1", input: true)
    done = runner.resume(thread_id: "t1", input: true)

    expect([ p1.interrupt_payload, p2.interrupt_payload, writes, done.state.last_message.content ]).to eq([ { amount: 5 }, { amount: 50_000 }, 1, "All done" ])
  end

  it "strips spoofed interrupt keys on completed steps, guards edge routers, and keeps thinking on post-yield interrupts" do
    spoof_graph = StateGraph::Graph.new(entry: :s, nodes: { s: ->(s) { StateGraph::StepOutput.new(state: s, metadata: { __sg_interrupted__: true }) } })
    spoof_res = described_class.new(graph: spoof_graph, checkpointer: memory_saver).call({}, thread_id: "t_spoof")
    edge_graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(s) { s } }, edges: { a: ->(_s) { StateGraph.interrupt(:bad) } })
    thinking = StateGraph::Thinking.new(text: "reason", provider: "anthropic")
    usage = StateGraph::Usage.new(input_tokens: 7, output_tokens: 3)
    hook_graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(s) { StateGraph::StepOutput.new(state: s, metadata: { usage: usage, thinking: thinking }) } })
    hook_res = described_class.new(graph: hook_graph, around_step: ->(_c, _s, &step) { step.call; StateGraph.interrupt(:post) }).call({})

    expect(memory_saver.latest(thread_id: "t_spoof").interrupted?).to be(false)
    expect(spoof_res).to be_completed
    expect { described_class.new(graph: edge_graph).call({}) }.to raise_error(StateGraph::RoutingError, /edge router/)
    expect([ hook_res.interrupted?, hook_res.total_usage, hook_res.thinking ]).to eq([ true, usage, [ thinking ] ])
  end

  it "requires initial_state when forking an interrupted checkpoint via Runner#call" do
    runner = described_class.new(graph: review_graph, checkpointer: memory_saver)
    paused = runner.call({ topic: "v0.2.0" }, thread_id: "t1")
    forked = runner.call({ draft: "forked" }, thread_id: "t1", checkpoint_id: paused.checkpoint_id)

    expect { runner.call(thread_id: "t1", checkpoint_id: paused.checkpoint_id) }.to raise_error(StateGraph::CheckpointError, /Runner#resume/)
    expect([ forked.interrupted?, forked.interrupt_payload ]).to eq([ true, { draft: "forked" } ])
  end
end
