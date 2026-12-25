require "spec_helper"

RSpec.describe "StateGraph.interrupt" do # rubocop:disable RSpec/DescribeClass
  it "is raised by StateGraph.interrupt with a deep-frozen payload and inherits StandardError only" do
    payload = { candidates: [ +"A", +"B" ] }

    expect { StateGraph.interrupt(payload) }.to raise_error(StateGraph::InterruptSignal) do |err|
      expect([ err.is_a?(StateGraph::Error), err.payload[:candidates].frozen?, err.payload[:candidates].first.frozen? ]).to eq([ false, true, true ])
    end
    expect(payload[:candidates].frozen?).to be(false)
  end

  it "defaults payload to nil when omitted" do
    expect { StateGraph.interrupt }.to raise_error(StateGraph::InterruptSignal, /interrupted/) do |err|
      expect(err.payload).to be_nil
    end
  end

  it "adds resumed?, resume_value, and interrupt_payload defaults and deep-freezing to Context" do
    default_ctx = StateGraph::Context.new(step_number: 1, node_name: :a)
    raw_value = { decision: +"ok" }
    raw_payload = { draft: +"hi" }
    resumed_ctx = StateGraph::Context.new(
      step_number: 1,
      node_name: :a,
      resume_value: raw_value,
      interrupt_payload: raw_payload,
      resumed: true
    )

    expect([ default_ctx.resumed?, default_ctx.resume_value, default_ctx.interrupt_payload ]).to eq([ false, nil, nil ])
    expect([ resumed_ctx.resumed?, resumed_ctx.resume_value[:decision].frozen?, resumed_ctx.interrupt_payload[:draft].frozen? ]).to eq([ true, true, true ])
    expect([ raw_value[:decision].frozen?, raw_payload[:draft].frozen? ]).to eq([ false, false ])
  end

  it "adds interrupted? and deep-frozen interrupt_payload to RunResult" do
    raw = { items: [ +"a" ] }
    result = StateGraph::RunResult.new(status: :interrupted, state: {}, trace: [], interrupt_payload: raw)

    expect([ result.interrupted?, result.completed?, result.failed? ]).to eq([ true, false, false ])
    expect(result.interrupt_payload[:items].frozen?).to be(true)
    expect(raw[:items].frozen?).to be(false)
  end

  it "persists interrupt flags in Checkpoint metadata, supports #with, and clears on interrupted: false" do
    cp = StateGraph::Checkpoint.new(thread_id: "t1", node_name: :gate, next_node: :gate, state: { count: 1 }, interrupted: true, interrupt_payload: { ask: "ok?" })
    cloned = cp.with(state: { count: 2 })
    cleared = cp.with(next_node: StateGraph::FINISH, interrupted: false)

    expect([ cp.interrupted?, cp.interrupt_payload ]).to eq([ true, { ask: "ok?" } ])
    expect([ cloned.interrupted?, cloned.interrupt_payload ]).to eq([ true, { ask: "ok?" } ])
    expect([ cleared.interrupted?, cleared.interrupt_payload, cleared.finished? ]).to eq([ false, nil, true ])
    expect { cp.with(bogus: 1) }.to raise_error(ArgumentError, /unknown keyword: :bogus/)
  end

  it "normalizes string-key interrupt metadata and guards interrupt_payload when not interrupted" do
    cp = StateGraph::Checkpoint.new(
      thread_id: "t1", node_name: :gate, next_node: :gate, state: {},
      metadata: { "__sg_interrupted__" => true, "__sg_interrupt_payload__" => { "q" => "ok?" } }
    )
    stale = StateGraph::Checkpoint.new(
      thread_id: "t1", node_name: :gate, next_node: :done, state: {},
      metadata: { __sg_interrupted__: false, __sg_interrupt_payload__: "stale" }
    )

    expect([ cp.interrupted?, cp.interrupt_payload ]).to eq([ true, { "q" => "ok?" } ])
    expect([ stale.interrupted?, stale.interrupt_payload ]).to eq([ false, nil ])
  end

  it "deep-freezes Set, Struct, cyclic containers, and Data subclasses overriding #to_h" do
    compact_data = Data.define(:a, :b) { def to_h = super.compact }
    pair_struct = Struct.new(:label)
    cyclic = []
    cyclic << cyclic
    frozen_data = StateGraph::Collection.deep_freeze(compact_data.new(a: +"x", b: nil))
    frozen_set = StateGraph::Collection.deep_freeze(Set.new([ +"s" ]))
    frozen_struct = StateGraph::Collection.deep_freeze(pair_struct.new(+"v"))
    frozen_cycle = StateGraph::Collection.deep_freeze(cyclic)

    expect([ frozen_data.a.frozen?, frozen_set.frozen?, frozen_set.first.frozen? ]).to eq([ true, true, true ])
    expect([ frozen_struct.frozen?, frozen_struct.label.frozen?, frozen_cycle.frozen?, frozen_cycle.first.equal?(frozen_cycle) ]).to eq([ true, true, true, true ])
  end

  it "rejects invalid Checkpoint interrupt combinations" do
    expect { StateGraph::Checkpoint.new(thread_id: "t1", node_name: :a, next_node: StateGraph::FINISH, state: {}, interrupted: true) }
      .to raise_error(StateGraph::ConfigurationError, /cannot be FINISH/)
    expect { StateGraph::Checkpoint.new(thread_id: "t1", node_name: :a, next_node: :a, state: {}, interrupt_payload: { x: 1 }) }
      .to raise_error(StateGraph::ConfigurationError, /requires interrupted: true/)
    expect { StateGraph::Checkpoint.new(thread_id: "t1", node_name: :a, next_node: :a, state: {}, interrupted: :yes) }
      .to raise_error(StateGraph::ConfigurationError, /must be true or false/)
  end

  it "round-trips interrupted Checkpoint metadata through Checkpointers::JsonSerializer" do
    serializer = StateGraph::Checkpointers::JsonSerializer.new
    cp = StateGraph::Checkpoint.new(thread_id: "t1", node_name: :gate, next_node: :gate, state: { step: 1 }, interrupted: true, interrupt_payload: { candidates: [ "A", "B" ] })
    restored = StateGraph::Checkpoint.new(
      thread_id: cp.thread_id, checkpoint_id: cp.checkpoint_id, node_name: cp.node_name, next_node: cp.next_node,
      state: serializer.load(serializer.dump(cp.state)), metadata: serializer.load(serializer.dump(cp.metadata))
    )

    expect([ restored.interrupted?, restored.interrupt_payload ]).to eq([ true, { candidates: [ "A", "B" ] } ])
  end
end
