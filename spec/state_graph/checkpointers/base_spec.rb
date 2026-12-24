require "spec_helper"

RSpec.describe StateGraph::Checkpointers::Base do
  let(:checkpoint) do
    StateGraph::Checkpoint.new(thread_id: "t1", node_name: :a, next_node: :b, state: { ok: true })
  end

  let(:failing_class) do
    Class.new(described_class) do
      def self.name
        "ExampleCheckpointer"
      end

      protected

      def write_checkpoint(_checkpoint)
        raise IOError, "disk full"
      end

      def read_latest(thread_id:)
        raise IOError, "connection lost for #{thread_id}"
      end

      def read_checkpoint(thread_id:, checkpoint_id:)
        raise IOError, "lookup failed for #{thread_id}/#{checkpoint_id}"
      end

      def read_history(thread_id:, limit:)
        raise IOError, "scan failed for #{thread_id} (#{limit})"
      end
    end
  end

  it "raises NotImplementedError when subclass hooks are omitted" do
    base = described_class.new

    expect { base.save(checkpoint) }.to raise_error(NotImplementedError, /#write_checkpoint/)
    expect { base.latest(thread_id: "t1") }.to raise_error(NotImplementedError, /#read_latest/)
    expect { base.fetch(thread_id: "t1", checkpoint_id: "c1") }.to raise_error(NotImplementedError, /#read_checkpoint/)
    expect { base.history(thread_id: "t1") }.to raise_error(NotImplementedError, /#read_history/)
  end

  it "validates checkpoint, thread_id, checkpoint_id, and limit arguments" do
    base = described_class.new

    expect { base.save(:bad) }.to raise_error(StateGraph::ConfigurationError, /checkpoint/)
    expect { base.latest(thread_id: " ") }.to raise_error(StateGraph::ConfigurationError, /thread_id/)
    expect { base.fetch(thread_id: "t1", checkpoint_id: "") }.to raise_error(StateGraph::ConfigurationError, /checkpoint_id/)
    expect { base.history(thread_id: "t1", limit: 0) }.to raise_error(StateGraph::ConfigurationError, /limit/)
  end

  it "wraps backend StandardErrors into CheckpointError preserving cause and cause_error" do
    store = failing_class.new

    expect { store.save(checkpoint) }.to raise_error(StateGraph::CheckpointError, /ExampleCheckpointer save failed: disk full/) do |err|
      expect([ err.cause_error.class, err.cause.class ]).to eq([ IOError, IOError ])
    end
    expect { store.latest(thread_id: "t1") }.to raise_error(StateGraph::CheckpointError, /connection lost/)
    expect { store.fetch(thread_id: "t1", checkpoint_id: "c1") }.to raise_error(StateGraph::CheckpointError, /lookup failed/)
  end
end
