module StateGraph
  module Checkpointers
    # Template Method base class for StateGraph checkpoint stores.
    #
    # Subclasses implement four focused hooks:
    #   1. #write_checkpoint(checkpoint)                   -> StateGraph::Checkpoint
    #      (or #write_checkpoint(checkpoint, expected_parent_id:) for atomic head CAS)
    #   2. #read_latest(thread_id:)                        -> StateGraph::Checkpoint | nil
    #   3. #read_checkpoint(thread_id:, checkpoint_id:)    -> StateGraph::Checkpoint | nil
    #   4. #read_history(thread_id:, limit:)               -> Array<StateGraph::Checkpoint>
    #
    # Consumers who prefer duck typing may implement #save, #latest, #fetch, and #history directly.
    class Base
      UNSET_PARENT = Object.new.freeze

      def save(checkpoint, expected_parent_id: UNSET_PARENT)
        raise ConfigurationError, "checkpoint must be a StateGraph::Checkpoint" unless checkpoint.is_a?(Checkpoint)
        if !expected_parent_id.equal?(UNSET_PARENT) && !expected_parent_id.nil?
          validate_id!(expected_parent_id, :expected_parent_id)
        end

        dispatch_write_checkpoint(checkpoint, expected_parent_id: expected_parent_id)
      rescue ConfigurationError, CheckpointError
        raise
      rescue StandardError => e
        raise CheckpointError.new(
          "#{checkpointer_name} save failed: #{e.message}",
          thread_id: checkpoint.thread_id,
          checkpoint_id: checkpoint.checkpoint_id,
          cause_error: e
        )
      end

      def latest(thread_id:)
        normalized_thread_id = validate_id!(thread_id, :thread_id)
        read_latest(thread_id: normalized_thread_id)
      rescue ConfigurationError, CheckpointError
        raise
      rescue StandardError => e
        raise CheckpointError.new(
          "#{checkpointer_name} latest failed: #{e.message}",
          thread_id: normalized_thread_id,
          cause_error: e
        )
      end

      def fetch(thread_id:, checkpoint_id:)
        normalized_thread_id = validate_id!(thread_id, :thread_id)
        normalized_checkpoint_id = validate_id!(checkpoint_id, :checkpoint_id)
        read_checkpoint(thread_id: normalized_thread_id, checkpoint_id: normalized_checkpoint_id)
      rescue ConfigurationError, CheckpointError
        raise
      rescue StandardError => e
        raise CheckpointError.new(
          "#{checkpointer_name} fetch failed: #{e.message}",
          thread_id: normalized_thread_id,
          checkpoint_id: normalized_checkpoint_id,
          cause_error: e
        )
      end

      def history(thread_id:, limit: nil)
        normalized_thread_id = validate_id!(thread_id, :thread_id)
        normalized_limit = validate_limit!(limit)
        entries = read_history(thread_id: normalized_thread_id, limit: normalized_limit)
        entries.frozen? ? entries : entries.dup.freeze
      rescue ConfigurationError, CheckpointError
        raise
      rescue StandardError => e
        raise CheckpointError.new(
          "#{checkpointer_name} history failed: #{e.message}",
          thread_id: normalized_thread_id,
          cause_error: e
        )
      end

      protected

      def write_checkpoint(_checkpoint)
        raise NotImplementedError, "#{self.class} must implement #write_checkpoint(checkpoint)"
      end

      def read_latest(thread_id:)
        raise NotImplementedError, "#{self.class} must implement #read_latest(thread_id:)"
      end

      def read_checkpoint(thread_id:, checkpoint_id:)
        raise NotImplementedError, "#{self.class} must implement #read_checkpoint(thread_id:, checkpoint_id:)"
      end

      def read_history(thread_id:, limit:)
        raise NotImplementedError, "#{self.class} must implement #read_history(thread_id:, limit:)"
      end

      def checkpointer_name
        self.class.name&.split("::")&.last || "Checkpointer"
      end

      def validate_serializer!(serializer)
        return serializer if serializer.respond_to?(:dump) && serializer.respond_to?(:load)

        raise ConfigurationError, "serializer must respond to #dump and #load"
      end

      def encode_node_ref(node)
        [ node.to_s, node.is_a?(Symbol) ? "symbol" : "string" ]
      end

      def decode_node_ref(raw, type)
        type == "symbol" ? raw.to_s.to_sym : raw.to_s
      end

      def time_to_unix_ns(time)
        utc = time.getutc
        (utc.to_i * 1_000_000_000) + utc.nsec
      end

      def unix_ns_to_time(ns)
        value = ns.to_i
        Time.at(value / 1_000_000_000, value % 1_000_000_000, :nanosecond).utc
      end

      private

      def dispatch_write_checkpoint(checkpoint, expected_parent_id:)
        accepts_cas = method(:write_checkpoint).parameters.any? do |type, name|
          type == :keyrest || ((type == :key || type == :keyreq) && name == :expected_parent_id)
        end
        if accepts_cas
          send(:write_checkpoint, checkpoint, expected_parent_id: expected_parent_id)
        else
          write_checkpoint(checkpoint)
        end
      end

      def validate_id!(value, field)
        unless value.is_a?(String) && !value.strip.empty?
          raise ConfigurationError, "#{field} must be a non-blank String"
        end

        value
      end

      def validate_limit!(limit)
        return nil if limit.nil?
        return limit if limit.is_a?(Integer) && limit.positive?

        raise ConfigurationError, "limit must be a positive Integer or nil"
      end
    end
  end
end
