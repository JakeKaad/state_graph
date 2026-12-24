require "spec_helper"

RSpec.describe StateGraph::Checkpointers::Redis do
  let(:fake_redis_class) do
    Class.new do
      attr_reader :calls, :ttls, :closed

      def initialize
        @hashes = Hash.new { |hash, key| hash[key] = {} }
        @lists = Hash.new { |hash, key| hash[key] = [] }
        @calls = []
        @ttls = {}
        @closed = false
      end

      def close
        @closed = true
      end

      def hget(key, field)
        @calls << [ :hget, key, field ]
        @hashes[key][field]
      end

      def eval(script, keys:, argv: [])
        @calls << [ :eval, keys, argv ]
        return eval_save(keys, argv) if script.equal?(StateGraph::Checkpointers::Redis::SAVE_SCRIPT)
        return eval_latest(keys) if script.equal?(StateGraph::Checkpointers::Redis::LATEST_SCRIPT)

        eval_history(keys, argv)
      end

      def seed_raw(key, field, value)
        @hashes[key][field] = value
      end

      private

      def eval_save(keys, argv)
        items_key, order_key = keys
        checkpoint_id, payload, ttl_arg, cas_arg = argv
        return 0 if @hashes[items_key].key?(checkpoint_id)
        return -1 unless cas_matches?(order_key, cas_arg.to_s)

        @hashes[items_key][checkpoint_id] = payload
        @lists[order_key] << checkpoint_id
        @ttls[items_key] = ttl_arg.to_i unless ttl_arg.empty?
        @ttls[order_key] = ttl_arg.to_i unless ttl_arg.empty?
        1
      end

      def cas_matches?(order_key, cas_arg)
        return true if cas_arg.empty?
        return @lists[order_key].empty? if cas_arg == "__nil__"

        @lists[order_key].last == cas_arg.delete_prefix("id:")
      end

      def eval_latest(keys)
        items_key, order_key = keys
        last_id = @lists[order_key].last
        last_id ? @hashes[items_key][last_id] : nil
      end

      def eval_history(keys, argv)
        items_key, order_key = keys
        start_index = argv[0].to_i
        ids = @lists[order_key]
        slice = start_index.zero? ? ids : ids.last(-start_index)
        slice.filter_map { |id| @hashes[items_key][id] }
      end
    end
  end

  it "uses Cluster-safe hash tags, forwards ttl, and round-trips StateGraph::State" do
    client = fake_redis_class.new
    store = described_class.new(client: client, key_prefix: "app:sg", ttl: 3600)
    state = StateGraph::State.new(messages: [ StateGraph::Message.user("hi") ], data: { count: 2 })
    cp = StateGraph::Checkpoint.new(thread_id: "thread-9", checkpoint_id: "c1", node_name: :step, next_node: StateGraph::FINISH, state: state)
    store.save(cp)

    expect(store.latest(thread_id: "thread-9")).to eq(cp)
    expect(store.fetch(thread_id: "thread-9", checkpoint_id: "c1")).to eq(cp)
    expect(client.ttls).to eq("app:sg:{thread-9}:items" => 3600, "app:sg:{thread-9}:order" => 3600)
  end

  it "percent-encodes braces in thread_id hash tags and exposes #close" do
    client = fake_redis_class.new
    store = described_class.new(client: client, key_prefix: "app:sg")
    store.save(StateGraph::Checkpoint.new(thread_id: "}run{1}%", checkpoint_id: "c1", node_name: :a, next_node: :b, state: {}))
    store.close

    expect(client.calls.first[1]).to eq([ "app:sg:{%7Drun%7B1%7D%25}:items", "app:sg:{%7Drun%7B1%7D%25}:order" ])
    expect(client.closed).to be(true)
  end

  it "returns chronological history slices and supports pool injection" do
    client = fake_redis_class.new
    pool = Struct.new(:client) { def with; yield(client); end }.new(client)
    store = described_class.new(pool: pool)
    cp1 = store.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :a, next_node: :b, state: { n: 1 }))
    cp2 = store.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c2", parent_id: "c1", node_name: :b, next_node: :c, state: { n: 2 }))
    cp3 = store.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c3", parent_id: "c2", node_name: :c, next_node: StateGraph::FINISH, state: { n: 3 }))

    expect(store.history(thread_id: "t1")).to eq([ cp1, cp2, cp3 ])
    expect(store.history(thread_id: "t1", limit: 2)).to eq([ cp2, cp3 ])
  end

  it "rejects duplicates, head CAS conflicts, and corrupted JSON envelopes" do
    client = fake_redis_class.new
    store = described_class.new(client: client)
    cp = StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :a, next_node: :b, state: {})
    cp2 = StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c2", node_name: :a, next_node: :b, state: {})
    store.save(cp, expected_parent_id: nil)
    client.seed_raw("state_graph:checkpoints:{t1}:items", "bad", "{corrupt")

    expect { store.save(cp) }.to raise_error(StateGraph::CheckpointError, /already exists/)
    expect { store.save(cp2, expected_parent_id: nil) }.to raise_error(StateGraph::CheckpointConflictError)
    expect { store.fetch(thread_id: "t1", checkpoint_id: "bad") }.to raise_error(StateGraph::CheckpointError, /envelope/)
  end

  it "validates client source, key_prefix braces, and ttl" do
    client = fake_redis_class.new

    expect { described_class.new }.to raise_error(StateGraph::ConfigurationError, /exactly one/)
    expect { described_class.new(client: client, key_prefix: "bad{tag}") }
      .to raise_error(StateGraph::ConfigurationError, /must not contain/)
    expect { described_class.new(client: client, ttl: 0) }.to raise_error(StateGraph::ConfigurationError, /ttl/)
  end
end
