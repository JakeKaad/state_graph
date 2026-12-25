module StateGraph
  # Directed state graph composed of self-validating Node, Entry, and Edge objects.
  class Graph
    FINISH = StateGraph::FINISH

    attr_reader :entry, :nodes, :edges, :max_steps, :reducer

    def initialize(entry:, nodes:, edges: {}, max_steps: 20, reducers: nil)
      @nodes = build_nodes(nodes)
      @entry = build_entry(entry, @nodes)
      @edges = build_edges(edges, @nodes)
      @max_steps = validate_max_steps!(max_steps)
      @reducer = Reducer.coerce(reducers)
      freeze
    end

    def node_for(name)
      nodes.fetch(name) do
        raise ConfigurationError, "Unknown node '#{name.inspect}'"
      end
    end

    def next_node_for(name, state, context: nil)
      edge = edges[name]
      return FINISH if edge.nil?

      edge.resolve(state, nodes: nodes, context: context)
    end

    def to_mermaid(direction: "TD")
      MermaidExporter.call(self, direction: direction)
    end

    private

    def build_nodes(nodes)
      # @type var built: Hash[Symbol | String, Node]
      built = {}
      case nodes
      when Hash
        raise ConfigurationError, "nodes must be a non-empty Hash or Array of StateGraph::Node" if nodes.empty?

        nodes.each do |name, value|
          node = Node.coerce(name, value)
          built[node.name] = node
        end
      when Array
        raise ConfigurationError, "nodes must be a non-empty Hash or Array of StateGraph::Node" if nodes.empty?

        nodes.each do |node|
          raise ConfigurationError, "nodes Array entries must be StateGraph::Node" unless node.is_a?(Node)
          raise ConfigurationError, "Duplicate node '#{node.name.inspect}'" if built.key?(node.name)

          built[node.name] = node
        end
      else
        raise ConfigurationError, "nodes must be a non-empty Hash or Array of StateGraph::Node"
      end

      built.freeze
    end

    def build_entry(entry, built_nodes)
      resolved = Entry.coerce(entry)
      resolved.validate_against!(built_nodes)
      resolved
    end

    def build_edges(edges, built_nodes)
      # @type var built: Hash[Symbol | String, Edge]
      built = {}
      case edges
      when Hash
        edges.each do |source, value|
          edge = Edge.coerce(source, value)
          edge.validate_against!(built_nodes)
          built[edge.source] = edge
        end
      when Array
        edges.each do |edge|
          raise ConfigurationError, "edges Array entries must be StateGraph::Edge" unless edge.is_a?(Edge)
          raise ConfigurationError, "Duplicate edge from '#{edge.source.inspect}'" if built.key?(edge.source)

          edge.validate_against!(built_nodes)
          built[edge.source] = edge
        end
      else
        raise ConfigurationError, "edges must be a Hash or Array of StateGraph::Edge"
      end

      built.freeze
    end

    def validate_max_steps!(max_steps)
      return max_steps if max_steps.is_a?(Integer) && max_steps.positive?

      raise ConfigurationError, "max_steps must be a positive Integer"
    end
  end
end
