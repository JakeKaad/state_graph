require "spec_helper"
require "json"

RSpec.describe StateGraph::Checkpointers::Postgres do
  let(:duplicate_error_class) do
    Class.new(StandardError) do
      attr_reader :sqlstate

      def initialize(message)
        @sqlstate = "23505"
        super(message)
      end
    end
  end

  let(:fake_pg_class) do
    dup_error = duplicate_error_class
    Class.new do
      const_set(:DUPLICATE_ERROR, dup_error)

      attr_reader :executed_sql, :rows, :closed
      attr_accessor :transaction_status

      def initialize(parse_jsonb: false, transaction_status: 0)
        @rows = []
        @seq = 0
        @executed_sql = []
        @parse_jsonb = parse_jsonb
        @transaction_status = transaction_status
        @closed = false
      end

      def close
        @closed = true
      end

      def exec_params(sql, params)
        @executed_sql << [ sql, params ]
        return [] if %w[BEGIN COMMIT ROLLBACK].include?(sql) || sql.start_with?("SAVEPOINT ", "RELEASE SAVEPOINT ", "ROLLBACK TO SAVEPOINT ", "SELECT pg_advisory_xact_lock")
        return handle_cas_insert(params) if sql.include?("IS NOT DISTINCT FROM $11")
        return handle_insert(params) if sql.start_with?("INSERT INTO")
        return handle_latest(params) if sql.include?("ORDER BY seq DESC LIMIT 1")
        return handle_fetch(params) if sql.include?("checkpoint_id = $2")
        return handle_history_desc(params) if sql.include?("ORDER BY seq DESC LIMIT $2")

        @rows.select { |row| row["thread_id"] == params[0] }.sort_by { |row| row["seq"] }
      end

      private

      def handle_cas_insert(params)
        exists = @rows.any? { |row| row["thread_id"] == params[0] && row["checkpoint_id"] == params[1] }
        raise self.class.const_get(:DUPLICATE_ERROR), "duplicate key value violates unique constraint" if exists

        head = @rows.select { |row| row["thread_id"] == params[0] }.max_by { |row| row["seq"] }&.dig("checkpoint_id")
        return [] unless head == params[10]

        handle_insert(params[0, 10])
        [ { "checkpoint_id" => params[1] } ]
      end

      def handle_insert(params)
        exists = @rows.any? { |row| row["thread_id"] == params[0] && row["checkpoint_id"] == params[1] }
        raise self.class.const_get(:DUPLICATE_ERROR), "duplicate key value violates unique constraint" if exists

        @seq += 1
        @rows << build_row(@seq, params)
        []
      end

      def handle_latest(params)
        matched = @rows.select { |row| row["thread_id"] == params[0] }.max_by { |row| row["seq"] }
        matched ? [ matched ] : []
      end

      def handle_fetch(params)
        matched = @rows.find { |row| row["thread_id"] == params[0] && row["checkpoint_id"] == params[1] }
        matched ? [ matched ] : []
      end

      def handle_history_desc(params)
        @rows.select { |row| row["thread_id"] == params[0] }.sort_by { |row| -row["seq"] }.first(params[1])
      end

      def build_row(seq, params)
        {
          "seq" => seq,
          "thread_id" => params[0],
          "checkpoint_id" => params[1],
          "parent_id" => params[2],
          "node_name" => params[3],
          "node_name_type" => params[4],
          "next_node" => params[5],
          "next_node_type" => params[6],
          "state" => @parse_jsonb ? params[7] : params[7],
          "metadata" => @parse_jsonb ? params[8] : params[8],
          "created_at_unix_ns" => params[9]
        }
      end
    end
  end

  it "exposes quoted read-only schema_sql and omits runtime setup!" do
    sql = described_class.schema_sql(table_name: "public.sg_checkpoints")
    store = described_class.new(connection: fake_pg_class.new, table_name: "public.sg_checkpoints")

    expect(store.respond_to?(:setup!)).to be(false)
    expect(sql).to include("CREATE TABLE IF NOT EXISTS \"public\".\"sg_checkpoints\"")
    expect(sql).to include("DEFAULT '{}'::jsonb")
    expect(sql).to include("idx_public_sg_checkpoints_thread_seq")
  end

  it "round-trips StateGraph::State, Symbol/String node names, and chronological limit history" do
    store = described_class.new(connection: fake_pg_class.new)
    state = StateGraph::State.new(messages: [ StateGraph::Message.user("hello") ], data: { turn: 1 })
    cp1 = store.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :draft, next_node: "critic", state: state))
    cp2 = store.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c2", parent_id: "c1", node_name: "critic", next_node: StateGraph::FINISH, state: state))

    expect(store.latest(thread_id: "t1")).to eq(cp2)
    expect(store.fetch(thread_id: "t1", checkpoint_id: "c1")).to eq(cp1)
    expect(store.history(thread_id: "t1", limit: 1)).to eq([ cp2 ])
    expect(store.history(thread_id: "t1")).to eq([ cp1, cp2 ])
  end

  it "casts jsonb to text so String states never double-parse under BasicTypeMapForResults" do
    conn = fake_pg_class.new(parse_jsonb: true)
    store = described_class.new(connection: conn)
    raw_tag = '{"__sg_type__":"Symbol","value":"injected"}'
    cp = store.save(StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :a, next_node: :b, state: raw_tag))

    expect(store.latest(thread_id: "t1").state).to eq(raw_tag)
    expect(store.latest(thread_id: "t1")).to eq(cp)
    expect(conn.executed_sql.last.first).to include("state::text AS state, metadata::text AS metadata")
  end

  it "supports ActiveRecord-style connection pools and does not close borrowed connections" do
    conn = fake_pg_class.new
    adapter = Struct.new(:raw) { def with_raw_connection; yield(raw); end }.new(conn)
    pool = Struct.new(:adapter) { def with_connection; yield(adapter); end }.new(adapter)
    pooled_store = described_class.new(pool: pool)
    cp = StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :a, next_node: :b, state: { ok: true })
    pooled_store.save(cp)
    described_class.new(connection: conn).close

    expect(pooled_store.latest(thread_id: "t1")).to eq(cp)
    expect(conn.closed).to be(false)
  end

  it "runs advisory-lock CAS as separate statements inside BEGIN/COMMIT and SAVEPOINT when ambient" do
    idle_conn = fake_pg_class.new(transaction_status: 0)
    ambient_conn = fake_pg_class.new(transaction_status: 2)
    cp = StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :a, next_node: :b, state: {})
    described_class.new(connection: idle_conn).save(cp, expected_parent_id: nil)
    described_class.new(connection: ambient_conn).save(cp, expected_parent_id: nil)

    expect(idle_conn.executed_sql.map(&:first).first(4)).to include("BEGIN", a_string_including("pg_advisory_xact_lock"), a_string_including("INSERT INTO"), "COMMIT")
    expect(ambient_conn.executed_sql.map(&:first).first(4)).to include("SAVEPOINT state_graph_cas", a_string_including("pg_advisory_xact_lock"), a_string_including("INSERT INTO"), "RELEASE SAVEPOINT state_graph_cas")
  end

  it "enforces optimistic head CAS and maps duplicate IDs (23505) to CheckpointError" do
    store = described_class.new(connection: fake_pg_class.new)
    cp1 = StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c1", node_name: :a, next_node: :b, state: {})
    cp2 = StateGraph::Checkpoint.new(thread_id: "t1", checkpoint_id: "c2", parent_id: nil, node_name: :a, next_node: :b, state: {})
    store.save(cp1, expected_parent_id: nil)

    expect { store.save(cp1) }.to raise_error(StateGraph::CheckpointError, /already exists/)
    expect { store.save(cp1, expected_parent_id: nil) }.to raise_error(StateGraph::CheckpointError, /already exists/)
    expect { store.save(cp2, expected_parent_id: nil) }.to raise_error(StateGraph::CheckpointConflictError)
  end

  it "truncates long index names to 63 bytes and validates connection source and table_name" do
    long_name = "public.#{'very_long_checkpoint_table_name_' * 2}x"

    expect(described_class.index_name_for(long_name).bytesize).to be <= 63
    expect { described_class.new }.to raise_error(StateGraph::ConfigurationError, /exactly one/)
    expect { described_class.new(connection: fake_pg_class.new, table_name: "x; DROP TABLE users") }
      .to raise_error(StateGraph::ConfigurationError, /table_name/)
    expect { described_class.new(connection: Object.new) }
      .to raise_error(StateGraph::ConfigurationError, /exec_params/)
  end
end
