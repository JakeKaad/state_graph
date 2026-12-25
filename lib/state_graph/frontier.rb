module StateGraph
  # @api private
  # Normalizes, merges, and inspects superstep execution frontiers.
  module Frontier
    class << self
      def normalize(target)
        return [] if target.nil? || target == StateGraph::FINISH
        return [ target ].freeze unless target.is_a?(Array)

        # @type var seen: Hash[Symbol | String, bool]
        seen = {}
        target.select do |entry|
          next false if entry.nil? || entry == StateGraph::FINISH
          next true if entry.is_a?(Send)
          next false if seen.key?(entry)

          seen[entry] = true
          true
        end.freeze
      end

      def merge(targets)
        normalize(targets.flat_map { |target| normalize(target) })
      end

      def single_node?(frontier)
        frontier.size == 1 && !frontier.first.is_a?(Send)
      end

      def node_name_for(entry)
        entry.is_a?(Send) ? entry.node_name : entry
      end
    end
  end
end
