module StateGraph
  # Renders a StateGraph topology as a Mermaid flowchart diagram.
  class MermaidExporter
    VALID_DIRECTIONS = %w[TD TB BT LR RL].freeze
    START_ID = "__start__".freeze
    FINISH_ID = "__finish__".freeze
    RESERVED_IDS = {
      "end" => true,
      "subgraph" => true,
      "graph" => true,
      "flowchart" => true,
      "direction" => true,
      "style" => true,
      "classdef" => true,
      "class" => true,
      "click" => true,
      "default" => true,
      "linkstyle" => true
    }.freeze

    def self.call(graph, direction: "TD")
      new(graph, direction: direction).call
    end

    def initialize(graph, direction: "TD")
      raise ConfigurationError, "graph must be a StateGraph::Graph" unless graph.is_a?(Graph)

      @graph = graph
      @direction = validate_direction!(direction)
      freeze
    end

    def call
      # @type var used_ids: Hash[String, bool]
      used_ids = { START_ID => true, FINISH_ID => true }
      node_ids = build_node_ids(used_ids)
      lines = [ "flowchart #{direction}", "  #{START_ID}([\"START\"])" ]

      graph.nodes.each_key do |name|
        lines << "  #{node_ids.fetch(name)}[\"#{escape_label(name)}\"]"
      end

      lines << "  #{FINISH_ID}([\"FINISH\"])"
      lines << "  #{START_ID} --> #{node_ids.fetch(graph.entry.node_name)}"

      graph.nodes.each_key do |name|
        append_edges_for(lines, name, node_ids, used_ids)
      end

      lines.join("\n")
    end

    private

    attr_reader :graph, :direction

    def validate_direction!(direction)
      normalized = direction.to_s.upcase
      return normalized if VALID_DIRECTIONS.include?(normalized)

      raise ConfigurationError, "Mermaid direction must be one of #{VALID_DIRECTIONS.join(', ')}"
    end

    def build_node_ids(used_ids)
      # @type var mapping: Hash[Symbol | String, String]
      mapping = {}
      graph.nodes.each_key do |name|
        mapping[name] = allocate_id(name, used_ids)
      end
      mapping.freeze
    end

    def allocate_id(raw_name, used_ids)
      sanitized = raw_name.to_s.gsub(/[^A-Za-z0-9_]/, "_")
      base = if sanitized.empty? ||
          sanitized.start_with?("__") ||
          sanitized.match?(/\A\d/) ||
          RESERVED_IDS.key?(sanitized.downcase)
        "node_#{sanitized}"
      else
        sanitized
      end

      candidate = base
      suffix = 2
      while used_ids.key?(candidate)
        candidate = "#{base}_#{suffix}"
        suffix += 1
      end

      used_ids[candidate] = true
      candidate
    end

    def target_id_for(target, node_ids)
      target == StateGraph::FINISH ? FINISH_ID : node_ids.fetch(target)
    end

    def append_edges_for(lines, name, node_ids, used_ids)
      source_id = node_ids.fetch(name)
      edge = graph.edges[name]

      if edge.nil?
        lines << "  #{source_id} --> #{FINISH_ID}"
      elsif edge.fan_out?
        edge.target.each do |dest|
          lines << "  #{source_id} --> #{target_id_for(dest, node_ids)}"
        end
      elsif !edge.conditional?
        lines << "  #{source_id} --> #{target_id_for(edge.target, node_ids)}"
      else
        append_conditional_edges(lines, source_id, edge.targets, node_ids, used_ids)
      end
    end

    def append_conditional_edges(lines, source_id, targets, node_ids, used_ids)
      case targets
      when Hash
        targets.each do |label, dest|
          lines << "  #{source_id} -.->|\"#{escape_label(label)}\"| #{target_id_for(dest, node_ids)}"
        end
      when Array
        targets.each do |dest|
          lines << "  #{source_id} -.->|\"conditional\"| #{target_id_for(dest, node_ids)}"
        end
      else
        dynamic_id = allocate_id("dynamic_#{source_id}", used_ids)
        lines << "  #{source_id} -.->|\"conditional\"| #{dynamic_id}([\"?\"])"
      end
    end

    def escape_label(value)
      value.to_s.gsub(/[\r\n]+/, " ").gsub('"', "&quot;").gsub("|", "&#124;").gsub("<", "&lt;").gsub(">", "&gt;")
    end
  end
end
