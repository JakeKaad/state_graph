require "spec_helper"

RSpec.describe StateGraph::Checkpointers::MemorySaver do
  let(:saver) { described_class.new }

  def build_checkpoint(thread_id:, checkpoint_id:, parent_id: nil, node_name: :a, next_node: :b, state: {})
    StateGraph::Checkpoint.new(
      thread_id: thread_id,
      checkpoint_id: checkpoint_id,
      parent_id: parent_id,
      node_name: node_name,
      next_node: next_node,
      state: state
    )
  end

  it "stores checkpoints in chronological order and returns frozen history slices" do
    cp1 = saver.save(build_checkpoint(thread_id: "t1", checkpoint_id: "c1", state: { step: 1 }))
    cp2 = saver.save(build_checkpoint(thread_id: "t1", checkpoint_id: "c2", parent_id: "c1", state: { step: 2 }))
    cp3 = saver.save(build_checkpoint(thread_id: "t1", checkpoint_id: "c3", parent_id: "c2", state: { step: 3 }))

    history = saver.history(thread_id: "t1")
    expect(history).to eq([ cp1, cp2, cp3 ])
    expect(history.frozen?).to be(true)
    expect(saver.history(thread_id: "t1", limit: 2)).to eq([ cp2, cp3 ])
    expect(saver.latest(thread_id: "t1")).to eq(cp3)
  end

  it "isolates threads and supports O(1) fetch by checkpoint_id" do
    cp_a = saver.save(build_checkpoint(thread_id: "alpha", checkpoint_id: "shared-id", state: { owner: "a" }))
    cp_b = saver.save(build_checkpoint(thread_id: "beta", checkpoint_id: "shared-id", state: { owner: "b" }))

    expect(saver.fetch(thread_id: "alpha", checkpoint_id: "shared-id")).to eq(cp_a)
    expect(saver.fetch(thread_id: "beta", checkpoint_id: "shared-id")).to eq(cp_b)
    expect(saver.fetch(thread_id: "alpha", checkpoint_id: "missing")).to be_nil
    expect(saver.history(thread_id: "missing")).to eq([])
  end

  it "rejects duplicate checkpoint_id within the same thread" do
    saver.save(build_checkpoint(thread_id: "t1", checkpoint_id: "dup"))

    expect { saver.save(build_checkpoint(thread_id: "t1", checkpoint_id: "dup")) }
      .to raise_error(StateGraph::CheckpointError, /already exists/)
  end

  it "handles concurrent saves and reads across multiple Ruby threads" do
    workers = Array.new(8) do |worker_idx|
      Thread.new do
        10.times do |step_idx|
          saver.save(build_checkpoint(thread_id: "t-#{worker_idx}", checkpoint_id: "c-#{step_idx}", state: { i: step_idx }))
          saver.history(thread_id: "t-#{worker_idx}", limit: 3)
        end
      end
    end
    workers.each(&:join)

    expect(saver.history(thread_id: "t-0").size).to eq(10)
    expect(saver.latest(thread_id: "t-7").checkpoint_id).to eq("c-9")
  end

  it "exposes Checkpointers::Memory alias, enforces expected_parent_id CAS, and freezes Message strings" do
    msg = StateGraph::Message.user(+"hello")
    saver.save(build_checkpoint(thread_id: "t1", checkpoint_id: "c1", state: StateGraph::State.new(messages: [ msg ])), expected_parent_id: nil)

    expect(StateGraph::Checkpointers::Memory).to eq(described_class)
    expect(msg.content.frozen?).to be(true)
    expect { saver.save(build_checkpoint(thread_id: "t1", checkpoint_id: "c2", parent_id: nil), expected_parent_id: nil) }
      .to raise_error(StateGraph::CheckpointConflictError, /expected parent nil/)
  end
end
