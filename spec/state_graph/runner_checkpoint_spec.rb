require "spec_helper"

RSpec.describe StateGraph::Runner do
  let(:memory_saver) { StateGraph::Checkpointers::MemorySaver.new }

  let(:linear_graph) do
    StateGraph::Graph.new(
      entry: :first,
      nodes: {
        first: ->(state) { state.merge(log: state[:log] + [ "first" ]) },
        second: ->(state) { state.merge(log: state[:log] + [ "second" ]) },
        third: ->(state) { state.merge(log: state[:log] + [ "third" ]) }
      },
      edges: { first: :second, second: :third }
    )
  end

  it "persists an ordered parent_id-linked checkpoint for every completed step" do
    runner = described_class.new(graph: linear_graph, checkpointer: memory_saver)
    result = runner.call({ log: [] }, thread_id: "t1")
    history = runner.history(thread_id: "t1")

    expect(result.thread_id).to eq("t1")
    expect(result.checkpoint_id).to eq(history.last.checkpoint_id)
    expect(history.map(&:node_name)).to eq([ :first, :second, :third ])
    expect(history.map(&:parent_id)).to eq([ nil, history[0].checkpoint_id, history[1].checkpoint_id ])
  end

  it "resumes from the latest checkpoint after a node failure" do
    should_fail = true
    second_node = ->(state) { should_fail ? raise("transient") : state.merge(log: state[:log] + [ "second" ]) }
    graph = StateGraph::Graph.new(
      entry: :first,
      nodes: { first: ->(state) { state.merge(log: state[:log] + [ "first" ]) }, second: second_node },
      edges: { first: :second }
    )
    runner = described_class.new(graph: graph, checkpointer: memory_saver)

    failed = runner.call({ log: [] }, thread_id: "t1", raise_on_error: false)
    should_fail = false
    resumed = runner.call(thread_id: "t1")

    expect([ failed.error.class, resumed.completed?, resumed.state ]).to eq([ StateGraph::NodeExecutionError, true, { log: [ "first", "second" ] } ])
  end

  it "resumes from the latest checkpoint after a routing failure" do
    bad_route = true
    graph = StateGraph::Graph.new(
      entry: :first,
      nodes: {
        first: ->(state) { state.merge(step: 1) },
        second: ->(state) { state.merge(step: 2) }
      },
      edges: { first: ->(_state) { bad_route ? :unknown_node : :second } }
    )
    runner = described_class.new(graph: graph, checkpointer: memory_saver)

    failed = runner.call({ step: 0 }, thread_id: "t1", raise_on_error: false)
    expect(failed.error).to be_a(StateGraph::RoutingError)
    expect(runner.history(thread_id: "t1")).to eq([])
  end

  it "forks execution from any historical checkpoint with optional state override" do
    runner = described_class.new(graph: linear_graph, checkpointer: memory_saver)
    runner.call({ log: [] }, thread_id: "t1")
    cp1 = runner.history(thread_id: "t1").first

    forked = runner.call({ log: [ "edited" ] }, thread_id: "t1", checkpoint_id: cp1.checkpoint_id)
    branch = runner.history(thread_id: "t1").select { |cp| cp.parent_id == cp1.checkpoint_id }

    expect(forked.state).to eq(log: [ "edited", "second", "third" ])
    expect(branch.map { |cp| cp.state[:log] }).to contain_exactly(
      [ "first", "second" ],
      [ "edited", "second" ]
    )
  end

  it "treats finished thread resume as idempotent and supports multi-turn continuation" do
    runner = described_class.new(graph: linear_graph, checkpointer: memory_saver)
    first_turn = runner.call({ log: [] }, thread_id: "t1")
    idempotent = runner.call(thread_id: "t1")
    second_turn = runner.call({ log: [ "turn2" ] }, thread_id: "t1")

    expect(idempotent.trace).to eq([])
    expect(idempotent.checkpoint_id).to eq(first_turn.checkpoint_id)
    expect(runner.history(thread_id: "t1")[3].parent_id).to eq(first_turn.checkpoint_id)
    expect(second_turn.state).to eq(log: [ "turn2", "first", "second", "third" ])
  end

  it "preserves completed-step usage telemetry when checkpointer save fails" do
    usage = StateGraph::Usage.new(input_tokens: 15, output_tokens: 5)
    graph = StateGraph::Graph.new(
      entry: :billable,
      nodes: { billable: ->(state) { StateGraph::StepOutput.new(state: state, metadata: { usage: usage }) } }
    )
    broken_saver = Class.new(StateGraph::Checkpointers::Base) do
      def write_checkpoint(_checkpoint) = raise(IOError, "write outage")
      def read_latest(thread_id:) = nil
      def read_checkpoint(thread_id:, checkpoint_id:) = nil
      def read_history(thread_id:, limit:) = []
    end.new
    result = described_class.new(graph: graph, checkpointer: broken_saver).call({}, thread_id: "t1", raise_on_error: false)

    expect(result.error).to be_a(StateGraph::CheckpointError)
    expect(result.error.total_usage).to eq(usage)
    expect([ result.error.cause_error.class, result.error.cause.class ]).to eq([ IOError, IOError ])
  end

  it "branches a new turn when forking with initial_state from a finished checkpoint" do
    runner = described_class.new(graph: linear_graph, checkpointer: memory_saver)
    turn1 = runner.call({ log: [ "t1" ] }, thread_id: "t1")
    runner.call({ log: [ "t2" ] }, thread_id: "t1")
    alt_turn2 = runner.call({ log: [ "alt" ] }, thread_id: "t1", checkpoint_id: turn1.checkpoint_id)

    expect(alt_turn2).to be_completed
    expect(alt_turn2.state).to eq(log: [ "alt", "first", "second", "third" ])
    expect(runner.history(thread_id: "t1").last(3).first.parent_id).to eq(turn1.checkpoint_id)
  end

  it "supports duck-typed checkpointers without inheriting Base" do
    store = {}
    duck = Object.new
    duck.define_singleton_method(:save) { |cp| store[cp.checkpoint_id] = cp }
    duck.define_singleton_method(:latest) { |thread_id:| store.values.reverse.find { |cp| cp.thread_id == thread_id } }
    duck.define_singleton_method(:fetch) { |thread_id:, checkpoint_id:| cp = store[checkpoint_id]; cp&.thread_id == thread_id ? cp : nil }
    duck.define_singleton_method(:history) { |thread_id:, limit: nil| list = store.values.select { |cp| cp.thread_id == thread_id }; limit ? list.last(limit) : list }

    result = described_class.new(graph: linear_graph, checkpointer: duck).call({ log: [] }, thread_id: "t1")

    expect(result).to be_completed
    expect(store.size).to eq(3)
  end

  it "validates checkpoint argument combinations and unfinished-thread overwrites" do
    plain_runner = described_class.new(graph: linear_graph)
    cp_runner = described_class.new(graph: linear_graph, checkpointer: memory_saver)

    expect { plain_runner.call({}, thread_id: "t1") }.to raise_error(StateGraph::ConfigurationError, /checkpointer/)
    expect { plain_runner.history(thread_id: "t1") }.to raise_error(StateGraph::ConfigurationError, /checkpointer/)
    expect { cp_runner.call({}, checkpoint_id: "c1") }.to raise_error(StateGraph::ConfigurationError, /thread_id/)
    expect { cp_runner.call(thread_id: "t1", checkpoint_id: "missing") }.to raise_error(StateGraph::CheckpointNotFoundError)
  end

  it "rejects initial_state on unfinished threads and missing nodes on changed graphs" do
    memory_saver.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :first, next_node: :ghost, state: { log: [] }))
    runner = described_class.new(graph: linear_graph, checkpointer: memory_saver)

    expect { runner.call({ log: [] }, thread_id: "t1") }.to raise_error(StateGraph::ConfigurationError, /unfinished thread/)
    expect { runner.call(thread_id: "t1") }.to raise_error(StateGraph::CheckpointError, /unknown node :ghost/)
  end

  it "raises CheckpointConflictError when a concurrent writer advances a linear thread" do
    interfered = false
    racing_graph = StateGraph::Graph.new(
      entry: :step,
      nodes: {
        step: lambda do |state|
          unless interfered
            interfered = true
            memory_saver.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "other", node_name: :step, next_node: StateGraph::FINISH, state: {}))
          end
          state
        end
      }
    )
    runner = described_class.new(graph: racing_graph, checkpointer: memory_saver)

    expect { runner.call({ log: [] }, thread_id: "t1") }.to raise_error(StateGraph::CheckpointConflictError)
  end
end
