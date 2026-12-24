require "spec_helper"

RSpec.describe StateGraph::Checkpoint do
  it "assigns default checkpoint_id, UTC created_at, and empty metadata" do
    local_time = Time.new(2026, 12, 24, 12, 0, 0, "-08:00")
    cp = described_class.new(
      thread_id: "thread-1",
      node_name: :draft,
      next_node: :critic,
      state: { count: 1 },
      created_at: local_time
    )

    expect(cp.checkpoint_id).to match(/\A[0-9a-f-]{36}\z/)
    expect(cp.created_at.utc?).to be(true)
    expect(cp.metadata).to eq({})
    expect(cp.finished?).to be(false)
  end

  it "reports finished? when next_node equals StateGraph::FINISH" do
    cp = described_class.new(thread_id: "t1", node_name: :done, next_node: StateGraph::FINISH, state: {})

    expect(cp.finished?).to be(true)
  end

  it "deep-freezes mutable state and metadata without mutating caller containers" do
    state = { "items" => [ +"a" ] }
    metadata = { "tag" => +"v1" }
    cp = described_class.new(thread_id: "t1", node_name: "a", next_node: "b", state: state, metadata: metadata)

    expect(cp.state["items"].frozen?).to be(true)
    expect(cp.metadata["tag"].frozen?).to be(true)
    expect(state["items"].frozen?).to be(false)
    expect(metadata["tag"].frozen?).to be(false)
  end

  it "rejects blank identifiers, invalid node refs, non-Hash metadata, and non-Time created_at" do
    expect { described_class.new(thread_id: " ", node_name: :a, next_node: :b, state: {}) }
      .to raise_error(StateGraph::ConfigurationError, /thread_id/)
    expect { described_class.new(thread_id: "t", checkpoint_id: "", node_name: :a, next_node: :b, state: {}) }
      .to raise_error(StateGraph::ConfigurationError, /checkpoint_id/)
    expect { described_class.new(thread_id: "t", parent_id: " ", node_name: :a, next_node: :b, state: {}) }
      .to raise_error(StateGraph::ConfigurationError, /parent_id/)
    expect { described_class.new(thread_id: "t", node_name: 123, next_node: :b, state: {}, metadata: []) }
      .to raise_error(StateGraph::ConfigurationError)
  end

  it "rejects non-Hash metadata and non-Time created_at" do
    expect { described_class.new(thread_id: "t", node_name: :a, next_node: :b, state: {}, metadata: :bad) }
      .to raise_error(StateGraph::ConfigurationError, /metadata/)
    expect { described_class.new(thread_id: "t", node_name: :a, next_node: :b, state: {}, created_at: "now") }
      .to raise_error(StateGraph::ConfigurationError, /created_at/)
  end

  it "rejects self-parent cycles and deep-freezes mutable Data.define members" do
    state_struct = Data.define(:tags)
    raw = state_struct.new(tags: [ +"alpha" ])
    cp = described_class.new(thread_id: "t1", node_name: :a, next_node: :b, state: raw)

    expect(cp.state.tags.frozen?).to be(true)
    expect(cp.state.tags.first.frozen?).to be(true)
    expect(raw.tags.frozen?).to be(false)
    expect { described_class.new(thread_id: "t", checkpoint_id: "same", parent_id: "same", node_name: :a, next_node: :b, state: {}) }
      .to raise_error(StateGraph::ConfigurationError, /parent_id must not equal checkpoint_id/)
  end
end
