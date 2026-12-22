module StateGraph
  # Immutable, self-validating entry pointer identifying a graph's starting node.
  class Entry
    attr_reader :node_name

    def self.coerce(value)
      return value if value.is_a?(Entry)

      new(node_name: value)
    end

    def initialize(node_name:)
      @node_name = validate_node_name!(node_name)
      freeze
    end

    def validate_against!(nodes)
      return if nodes.key?(node_name)

      raise ConfigurationError, "Entry node '#{node_name.inspect}' does not exist in nodes"
    end

    def ==(other)
      other.is_a?(Entry) && node_name == other.node_name
    end
    alias eql? ==

    def hash
      [ self.class, node_name ].hash
    end

    private

    def validate_node_name!(node_name)
      case node_name
      when Symbol
        raise ConfigurationError, "Entry node_name must be a non-empty Symbol or String" if node_name.to_s.strip.empty?
        raise ConfigurationError, "Entry node cannot be FINISH" if node_name == StateGraph::FINISH

        node_name
      when String
        raise ConfigurationError, "Entry node_name must be a non-empty Symbol or String" if node_name.strip.empty?

        node_name.dup.freeze
      else
        raise ConfigurationError, "Entry node_name must be a non-empty Symbol or String"
      end
    end
  end
end
