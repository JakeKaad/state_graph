module StateGraph
  module Checkpointers
    # Thread-safe in-memory checkpointer for unit tests, local development, and single-process scripts.
    # For multi-instance / Kubernetes deployments, use Checkpointers::Postgres or Checkpointers::Redis.
    class MemorySaver < Base
      def initialize
        @mutex = Mutex.new
        # @type var threads: Hash[String, Array[Checkpoint]]
        threads = {}
        @threads = threads
        # @type var index: Hash[String, Hash[String, Checkpoint]]
        index = {}
        @index = index
        freeze
      end

      protected

      def write_checkpoint(checkpoint, expected_parent_id: UNSET_PARENT)
        mutex.synchronize do
          thread_index = (index[checkpoint.thread_id] ||= {})
          if thread_index.key?(checkpoint.checkpoint_id)
            raise CheckpointError.new(
              "Checkpoint '#{checkpoint.checkpoint_id}' already exists for thread '#{checkpoint.thread_id}'",
              thread_id: checkpoint.thread_id,
              checkpoint_id: checkpoint.checkpoint_id
            )
          end

          unless expected_parent_id.equal?(UNSET_PARENT)
            current_head = threads[checkpoint.thread_id]&.last&.checkpoint_id
            if current_head != expected_parent_id
              raise CheckpointConflictError.new(
                "Concurrent checkpoint conflict on thread '#{checkpoint.thread_id}': " \
                "expected parent #{expected_parent_id.inspect}, got #{current_head.inspect}",
                thread_id: checkpoint.thread_id,
                checkpoint_id: checkpoint.checkpoint_id
              )
            end
          end

          thread_index[checkpoint.checkpoint_id] = checkpoint
          (threads[checkpoint.thread_id] ||= []) << checkpoint
          checkpoint
        end
      end

      def read_latest(thread_id:)
        mutex.synchronize { threads[thread_id]&.last }
      end

      def read_checkpoint(thread_id:, checkpoint_id:)
        mutex.synchronize { index.dig(thread_id, checkpoint_id) }
      end

      def read_history(thread_id:, limit:)
        mutex.synchronize do
          entries = threads[thread_id]
          if entries.nil? || entries.empty?
            # @type var empty: Array[Checkpoint]
            empty = []
            return empty.freeze
          end

          (limit ? entries.last(limit) : entries).dup.freeze
        end
      end

      private

      attr_reader :mutex, :threads, :index
    end

    Memory = MemorySaver
  end
end
