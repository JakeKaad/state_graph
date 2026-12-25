require "digest"
require "json"

module StateGraph
  module Checkpointers
    # Durable, multi-pod Kubernetes-ready checkpointer backed by PostgreSQL (JSONB + BIGSERIAL ordering).
    # Lazily requires "pg" only when instantiated with url:, keeping state_graph zero-dependency.
    # For multi-threaded servers (Puma, Sidekiq, Solid Queue), prefer pool: (including ActiveRecord::Base.connection_pool).
    class Postgres < Base
      TABLE_NAME_PATTERN = /\A[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)?\z/i
      MAX_IDENTIFIER_BYTES = 63
      UNIQUE_VIOLATION_SQLSTATE = "23505".freeze
      SELECT_COLUMNS = "thread_id, checkpoint_id, parent_id, node_name, node_name_type, " \
                       "next_node, next_node_type, state::text AS state, metadata::text AS metadata, " \
                       "created_at_unix_ns".freeze

      def self.schema_sql(table_name: "state_graph_checkpoints")
        validated = validate_table_name!(table_name)
        quoted = quote_table_name(validated)
        index_name = index_name_for(validated)
        <<~SQL
          CREATE TABLE IF NOT EXISTS #{quoted} (
            seq BIGSERIAL PRIMARY KEY,
            thread_id TEXT NOT NULL,
            checkpoint_id TEXT NOT NULL,
            parent_id TEXT,
            node_name TEXT NOT NULL,
            node_name_type TEXT NOT NULL,
            next_node TEXT NOT NULL,
            next_node_type TEXT NOT NULL,
            state JSONB NOT NULL,
            metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
            created_at_unix_ns BIGINT NOT NULL,
            created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
            UNIQUE (thread_id, checkpoint_id)
          );
          CREATE INDEX IF NOT EXISTS "#{index_name}" ON #{quoted} (thread_id, seq DESC);
        SQL
      end

      def self.validate_table_name!(table_name)
        unless table_name.is_a?(String) && TABLE_NAME_PATTERN.match?(table_name)
          raise ConfigurationError, "table_name must be a valid PostgreSQL identifier (got #{table_name.inspect})"
        end

        table_name.frozen? ? table_name : table_name.dup.freeze
      end

      def self.quote_table_name(table_name)
        validated = validate_table_name!(table_name)
        validated.split(".").map { |part| "\"#{part}\"" }.join(".")
      end

      def self.index_name_for(table_name)
        validated = validate_table_name!(table_name)
        slug = validated.tr(".", "_")
        candidate = "idx_#{slug}_thread_seq"
        return candidate if candidate.bytesize <= MAX_IDENTIFIER_BYTES

        digest = Digest::SHA256.hexdigest(validated)[0, 8]
        "#{candidate.byteslice(0, MAX_IDENTIFIER_BYTES - 9)}_#{digest}"
      end

      def initialize(
        connection: nil,
        pool: nil,
        url: nil,
        table_name: "state_graph_checkpoints",
        serializer: JsonSerializer.new
      )
        @connection, @pool = resolve_connection_source!(connection: connection, pool: pool, url: url)
        @owns_connection = !url.nil?
        @connection_mutex = @pool.nil? ? Mutex.new : nil
        @table_name = self.class.validate_table_name!(table_name)
        @quoted_table_name = self.class.quote_table_name(@table_name)
        @serializer = validate_serializer!(serializer)
        freeze
      end

      def close
        return nil if !owns_connection || !pool.nil? || connection.nil?

        close_proc = -> { unwrap_raw_connection(connection) { |raw| raw.close if raw.respond_to?(:close) } }
        connection_mutex ? connection_mutex.synchronize(&close_proc) : close_proc.call
      end

      protected

      def write_checkpoint(checkpoint, expected_parent_id: UNSET_PARENT)
        node_name, node_name_type = encode_node_ref(checkpoint.node_name)
        next_node, next_node_type = encode_node_ref(checkpoint.next_node)
        dumped_state = serializer.dump(checkpoint.state)
        dumped_metadata = serializer.dump(checkpoint.metadata)
        params = [
          checkpoint.thread_id,
          checkpoint.checkpoint_id,
          checkpoint.parent_id,
          node_name,
          node_name_type,
          next_node,
          next_node_type,
          dumped_state,
          dumped_metadata,
          time_to_unix_ns(checkpoint.created_at)
        ]

        insert_checkpoint!(checkpoint, params: params, expected_parent_id: expected_parent_id)
        checkpoint
      end

      def read_latest(thread_id:)
        sql = "SELECT #{SELECT_COLUMNS} FROM #{quoted_table_name} WHERE thread_id = $1 ORDER BY seq DESC LIMIT 1"
        row = exec_query(sql, [ thread_id ]).first
        row ? decode_row(row) : nil
      end

      def read_checkpoint(thread_id:, checkpoint_id:)
        sql = "SELECT #{SELECT_COLUMNS} FROM #{quoted_table_name} WHERE thread_id = $1 AND checkpoint_id = $2 LIMIT 1"
        row = exec_query(sql, [ thread_id, checkpoint_id ]).first
        row ? decode_row(row) : nil
      end

      def read_history(thread_id:, limit:)
        if limit.nil?
          sql = "SELECT #{SELECT_COLUMNS} FROM #{quoted_table_name} WHERE thread_id = $1 ORDER BY seq ASC"
          exec_query(sql, [ thread_id ]).map { |row| decode_row(row) }
        else
          sql = "SELECT #{SELECT_COLUMNS} FROM #{quoted_table_name} WHERE thread_id = $1 ORDER BY seq DESC LIMIT $2"
          exec_query(sql, [ thread_id, limit ]).map { |row| decode_row(row) }.reverse
        end
      end

      private

      attr_reader :connection, :pool, :owns_connection, :connection_mutex, :table_name, :quoted_table_name, :serializer

      def insert_checkpoint!(checkpoint, params:, expected_parent_id:)
        if expected_parent_id.equal?(UNSET_PARENT)
          sql = "INSERT INTO #{quoted_table_name} " \
                "(thread_id, checkpoint_id, parent_id, node_name, node_name_type, " \
                "next_node, next_node_type, state, metadata, created_at_unix_ns) " \
                "VALUES ($1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9::jsonb, $10)"
          exec_query(sql, params)
        else
          rows = insert_with_advisory_lock(checkpoint, params: params, expected_parent_id: expected_parent_id)
          if rows.empty?
            raise CheckpointConflictError.new(
              "Concurrent checkpoint conflict on thread '#{checkpoint.thread_id}'",
              thread_id: checkpoint.thread_id,
              checkpoint_id: checkpoint.checkpoint_id
            )
          end
        end
      rescue StandardError => e
        raise if e.is_a?(CheckpointConflictError)
        raise unless unique_violation?(e)

        raise CheckpointError.new(
          "Checkpoint '#{checkpoint.checkpoint_id}' already exists for thread '#{checkpoint.thread_id}'",
          thread_id: checkpoint.thread_id,
          checkpoint_id: checkpoint.checkpoint_id,
          cause_error: e
        )
      end

      # Uses two separate SQL statements inside a transaction/savepoint so READ COMMITTED
      # acquires a fresh post-lock MVCC snapshot before checking the thread head checkpoint.
      def insert_with_advisory_lock(checkpoint, params:, expected_parent_id:)
        lock_sql = "SELECT pg_advisory_xact_lock(hashtext('state_graph'), hashtext($1))"
        cas_sql = "INSERT INTO #{quoted_table_name} " \
                  "(thread_id, checkpoint_id, parent_id, node_name, node_name_type, " \
                  "next_node, next_node_type, state, metadata, created_at_unix_ns) " \
                  "SELECT $1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9::jsonb, $10 " \
                  "WHERE EXISTS (SELECT 1 FROM #{quoted_table_name} WHERE thread_id = $1 AND checkpoint_id = $2) " \
                  "OR (SELECT checkpoint_id FROM #{quoted_table_name} " \
                  "WHERE thread_id = $1 ORDER BY seq DESC LIMIT 1) IS NOT DISTINCT FROM $11 " \
                  "RETURNING checkpoint_id"
        # @type var empty_params: Array[untyped]
        empty_params = []

        with_connection do |raw_conn|
          ambient = raw_conn.respond_to?(:transaction_status) && [ 1, 2 ].include?(raw_conn.transaction_status)
          exec_on_connection(raw_conn, ambient ? "SAVEPOINT state_graph_cas" : "BEGIN", empty_params)
          begin
            exec_on_connection(raw_conn, lock_sql, [ checkpoint.thread_id ])
            rows = exec_on_connection(raw_conn, cas_sql, params + [ expected_parent_id ])
            exec_on_connection(raw_conn, ambient ? "RELEASE SAVEPOINT state_graph_cas" : "COMMIT", empty_params)
            rows
          rescue StandardError
            rollback_cas_transaction(raw_conn, ambient: ambient)
            raise
          end
        end
      end

      def rollback_cas_transaction(raw_conn, ambient:)
        # @type var empty_params: Array[untyped]
        empty_params = []
        if ambient
          exec_on_connection(raw_conn, "ROLLBACK TO SAVEPOINT state_graph_cas", empty_params)
          exec_on_connection(raw_conn, "RELEASE SAVEPOINT state_graph_cas", empty_params)
        else
          exec_on_connection(raw_conn, "ROLLBACK", empty_params)
        end
      rescue StandardError
        nil
      end

      def exec_on_connection(raw_conn, sql, params)
        result = raw_conn.exec_params(sql, params)
        begin
          result.to_a
        ensure
          result.clear if !result.is_a?(Array) && result.respond_to?(:clear)
        end
      end

      def exec_query(sql, params)
        with_connection { |raw_conn| exec_on_connection(raw_conn, sql, params) }
      end

      def resolve_connection_source!(connection:, pool:, url:)
        provided = [ connection, pool, url ].count { |source| !source.nil? }
        raise ConfigurationError, "Specify exactly one of connection:, pool:, or url:" unless provided == 1

        if !connection.nil?
          unless valid_connection?(connection)
            raise ConfigurationError, "connection must respond to #exec_params, #with_raw_connection, or #raw_connection"
          end

          [ connection, nil ]
        elsif !pool.nil?
          unless pool.respond_to?(:with) || pool.respond_to?(:with_connection)
            raise ConfigurationError, "pool must respond to #with or #with_connection"
          end

          [ nil, pool ]
        else
          unless url.is_a?(String) && !url.strip.empty?
            raise ConfigurationError, "url must be a non-blank String"
          end

          require "pg"
          pg_class = Object.const_get(:PG)
          [ pg_class.connect(url), nil ]
        end
      end

      def valid_connection?(conn)
        conn.respond_to?(:exec_params) || conn.respond_to?(:with_raw_connection) || conn.respond_to?(:raw_connection)
      end

      def with_connection(&block)
        if !pool.nil?
          checkout = ->(conn) { unwrap_raw_connection(conn, &block) }
          return pool.respond_to?(:with) ? pool.with(&checkout) : pool.with_connection(&checkout)
        end

        run = -> { unwrap_raw_connection(connection, &block) }
        connection_mutex ? connection_mutex.synchronize(&run) : run.call
      end

      def unwrap_raw_connection(conn, &block)
        return yield(conn) if conn.respond_to?(:exec_params)
        return conn.with_raw_connection(&block) if conn.respond_to?(:with_raw_connection)

        yield(conn.raw_connection)
      end

      def decode_row(row)
        Checkpoint.new(
          thread_id: row.fetch("thread_id"),
          checkpoint_id: row.fetch("checkpoint_id"),
          parent_id: row["parent_id"],
          node_name: decode_node_ref(row.fetch("node_name"), row.fetch("node_name_type")),
          next_node: decode_node_ref(row.fetch("next_node"), row.fetch("next_node_type")),
          state: decode_json_column(row.fetch("state")),
          metadata: decode_json_column(row.fetch("metadata")),
          created_at: unix_ns_to_time(row.fetch("created_at_unix_ns"))
        )
      end

      def decode_json_column(raw)
        encoded = raw.is_a?(String) ? raw : JSON.generate(raw)
        serializer.load(encoded)
      end

      def unique_violation?(error)
        candidates = [ error ]
        candidates << error.cause unless error.cause.nil?
        candidates.any? do |candidate|
          candidate.class.name == "PG::UniqueViolation" ||
            candidate.class.name == "ActiveRecord::RecordNotUnique" ||
            (candidate.respond_to?(:sqlstate) && candidate.sqlstate == UNIQUE_VIOLATION_SQLSTATE) ||
            error_result_sqlstate(candidate) == UNIQUE_VIOLATION_SQLSTATE ||
            candidate.message.include?("duplicate key value violates unique constraint")
        end
      end

      def error_result_sqlstate(error)
        return nil unless error.respond_to?(:result)

        result = error.result
        return nil unless result.respond_to?(:error_field)
        return nil unless Object.const_defined?(:PG)

        pg = Object.const_get(:PG)
        return nil unless pg.const_defined?(:Result)

        pg_result = pg.const_get(:Result)
        return nil unless pg_result.const_defined?(:PG_DIAG_SQLSTATE)

        result.error_field(pg_result.const_get(:PG_DIAG_SQLSTATE))
      end
    end
  end
end
