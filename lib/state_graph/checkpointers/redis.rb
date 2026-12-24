require "json"

module StateGraph
  module Checkpointers
    # Fast, multi-pod Kubernetes-ready checkpointer backed by Redis.
    # Uses Cluster-safe {thread_id} hash tags and atomic Lua scripts so partial writes cannot occur.
    # Configure Redis with `maxmemory-policy noeviction` for durable checkpoint retention.
    # Lazily requires "redis" only when instantiated with url:, keeping state_graph zero-dependency.
    class Redis < Base
      SAVE_SCRIPT = <<~LUA.freeze
        if redis.call("HEXISTS", KEYS[1], ARGV[1]) == 1 then
          return 0
        end
        if ARGV[4] == "__nil__" then
          if redis.call("LLEN", KEYS[2]) ~= 0 then
            return -1
          end
        elseif ARGV[4] ~= "" then
          local expected = string.sub(ARGV[4], 4)
          if redis.call("LINDEX", KEYS[2], -1) ~= expected then
            return -1
          end
        end
        redis.call("HSET", KEYS[1], ARGV[1], ARGV[2])
        redis.call("RPUSH", KEYS[2], ARGV[1])
        if ARGV[3] ~= "" then
          local ttl = tonumber(ARGV[3])
          redis.call("EXPIRE", KEYS[1], ttl)
          redis.call("EXPIRE", KEYS[2], ttl)
        end
        return 1
      LUA

      LATEST_SCRIPT = <<~LUA.freeze
        local cid = redis.call("LINDEX", KEYS[2], -1)
        if not cid then
          return nil
        end
        return redis.call("HGET", KEYS[1], cid)
      LUA

      HISTORY_SCRIPT = <<~LUA.freeze
        local ids = redis.call("LRANGE", KEYS[2], tonumber(ARGV[1]), -1)
        local out = {}
        for i = 1, #ids do
          local entry = redis.call("HGET", KEYS[1], ids[i])
          if entry then
            table.insert(out, entry)
          end
        end
        return out
      LUA

      def initialize(
        client: nil,
        pool: nil,
        url: nil,
        key_prefix: "state_graph:checkpoints",
        ttl: nil,
        serializer: JsonSerializer.new
      )
        @client, @pool = resolve_client_source!(client: client, pool: pool, url: url)
        @key_prefix = validate_key_prefix!(key_prefix)
        @ttl = validate_ttl!(ttl)
        @serializer = validate_serializer!(serializer)
        freeze
      end

      def close
        return nil if !pool.nil? || client.nil? || !client.respond_to?(:close)

        client.close
      end

      protected

      def write_checkpoint(checkpoint, expected_parent_id: UNSET_PARENT)
        keys = [ items_key(checkpoint.thread_id), order_key(checkpoint.thread_id) ]
        cas_arg = encode_cas_arg(expected_parent_id)
        argv = [ checkpoint.checkpoint_id, encode_envelope(checkpoint), ttl ? ttl.to_s : "", cas_arg ]
        result = with_client { |conn| conn.eval(SAVE_SCRIPT, keys: keys, argv: argv) }
        if result == 0
          raise CheckpointError.new(
            "Checkpoint '#{checkpoint.checkpoint_id}' already exists for thread '#{checkpoint.thread_id}'",
            thread_id: checkpoint.thread_id,
            checkpoint_id: checkpoint.checkpoint_id
          )
        elsif result == -1
          raise CheckpointConflictError.new(
            "Concurrent checkpoint conflict on thread '#{checkpoint.thread_id}'",
            thread_id: checkpoint.thread_id,
            checkpoint_id: checkpoint.checkpoint_id
          )
        end
        checkpoint
      end

      def read_latest(thread_id:)
        keys = [ items_key(thread_id), order_key(thread_id) ]
        # @type var empty_argv: Array[String]
        empty_argv = []
        raw = with_client { |conn| conn.eval(LATEST_SCRIPT, keys: keys, argv: empty_argv) }
        raw ? decode_envelope(raw) : nil
      end

      def read_checkpoint(thread_id:, checkpoint_id:)
        raw = with_client { |conn| conn.hget(items_key(thread_id), checkpoint_id) }
        raw ? decode_envelope(raw) : nil
      end

      def read_history(thread_id:, limit:)
        keys = [ items_key(thread_id), order_key(thread_id) ]
        start_index = limit ? -limit : 0
        raw_list = with_client { |conn| conn.eval(HISTORY_SCRIPT, keys: keys, argv: [ start_index.to_s ]) }
        Array(raw_list).map { |entry| decode_envelope(entry) }
      end

      private

      attr_reader :client, :pool, :key_prefix, :ttl, :serializer

      def resolve_client_source!(client:, pool:, url:)
        provided = [ client, pool, url ].count { |source| !source.nil? }
        raise ConfigurationError, "Specify exactly one of client:, pool:, or url:" unless provided == 1

        if !client.nil?
          unless client.respond_to?(:eval) && client.respond_to?(:hget)
            raise ConfigurationError, "client must respond to #eval and #hget"
          end

          [ client, nil ]
        elsif !pool.nil?
          raise ConfigurationError, "pool must respond to #with" unless pool.respond_to?(:with)

          [ nil, pool ]
        else
          unless url.is_a?(String) && !url.strip.empty?
            raise ConfigurationError, "url must be a non-blank String"
          end

          require "redis"
          redis_class = Object.const_get(:Redis)
          [ redis_class.new(url: url), nil ]
        end
      end

      def validate_key_prefix!(prefix)
        unless prefix.is_a?(String) && !prefix.strip.empty?
          raise ConfigurationError, "key_prefix must be a non-blank String"
        end
        if prefix.include?("{") || prefix.include?("}")
          raise ConfigurationError, "key_prefix must not contain '{' or '}'"
        end

        prefix.frozen? ? prefix : prefix.dup.freeze
      end

      def validate_ttl!(value)
        return nil if value.nil?
        return value if value.is_a?(Integer) && value.positive?

        raise ConfigurationError, "ttl must be a positive Integer or nil"
      end

      def encode_cas_arg(expected_parent_id)
        return "" if expected_parent_id.equal?(UNSET_PARENT)
        return "__nil__" if expected_parent_id.nil?

        "id:#{expected_parent_id}"
      end

      def with_client(&block)
        return pool.with(&block) unless pool.nil?

        yield(client)
      end

      def hash_tag_for(thread_id)
        thread_id.gsub(/[%{}]/) { |char| format("%%%02X", char.ord) }
      end

      def items_key(thread_id)
        "#{key_prefix}:{#{hash_tag_for(thread_id)}}:items"
      end

      def order_key(thread_id)
        "#{key_prefix}:{#{hash_tag_for(thread_id)}}:order"
      end

      def encode_envelope(checkpoint)
        node_name, node_name_type = encode_node_ref(checkpoint.node_name)
        next_node, next_node_type = encode_node_ref(checkpoint.next_node)
        JSON.generate(
          "thread_id" => checkpoint.thread_id,
          "checkpoint_id" => checkpoint.checkpoint_id,
          "parent_id" => checkpoint.parent_id,
          "node_name" => node_name,
          "node_name_type" => node_name_type,
          "next_node" => next_node,
          "next_node_type" => next_node_type,
          "created_at_unix_ns" => time_to_unix_ns(checkpoint.created_at),
          "state" => serializer.dump(checkpoint.state),
          "metadata" => serializer.dump(checkpoint.metadata)
        )
      end

      def decode_envelope(raw)
        envelope = JSON.parse(raw)
        Checkpoint.new(
          thread_id: envelope.fetch("thread_id"),
          checkpoint_id: envelope.fetch("checkpoint_id"),
          parent_id: envelope["parent_id"],
          node_name: decode_node_ref(envelope.fetch("node_name"), envelope.fetch("node_name_type")),
          next_node: decode_node_ref(envelope.fetch("next_node"), envelope.fetch("next_node_type")),
          state: serializer.load(envelope.fetch("state")),
          metadata: serializer.load(envelope.fetch("metadata")),
          created_at: unix_ns_to_time(envelope.fetch("created_at_unix_ns"))
        )
      rescue JSON::ParserError, KeyError => e
        raise CheckpointError.new("Failed to decode Redis checkpoint envelope: #{e.message}", cause_error: e)
      end
    end
  end
end
