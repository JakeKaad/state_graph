module StateGraph
  # Immutable, self-validating graph node pairing a name with a callable handler.
  class Node
    attr_reader :name, :handler

    def self.coerce(name, value)
      if value.is_a?(self)
        if value.name != name
          raise ConfigurationError, "Node key '#{name.inspect}' does not match Node#name '#{value.name.inspect}'"
        end

        return value
      end

      new(name: name, handler: value)
    end

    def initialize(name:, handler:)
      @name = validate_name!(name)
      @handler = validate_handler!(handler, @name)
      @accepts_context = Callable.accepts_context_keyword?(@handler)
      freeze
    end

    def call(state, context: nil)
      if accepts_context?
        handler.call(state, context: context)
      else
        handler.call(state)
      end
    end

    def accepts_context?
      accepts_context
    end

    def ==(other)
      other.is_a?(Node) && name == other.name && handler == other.handler
    end
    alias eql? ==

    def hash
      [ self.class, name, handler ].hash
    end

    private

    attr_reader :accepts_context

    def validate_name!(name)
      case name
      when Symbol
        raise ConfigurationError, "Node name must be a non-empty Symbol or String" if name.to_s.strip.empty?
        if name == StateGraph::FINISH
          raise ConfigurationError, "Node name cannot be reserved FINISH sentinel '#{StateGraph::FINISH.inspect}'"
        end

        name
      when String
        raise ConfigurationError, "Node name must be a non-empty Symbol or String" if name.strip.empty?

        name.dup.freeze
      else
        raise ConfigurationError, "Node name must be a non-empty Symbol or String"
      end
    end

    def validate_handler!(handler, node_name)
      return handler if handler.respond_to?(:call)

      raise ConfigurationError, "Node '#{node_name.inspect}' must respond to #call"
    end
  end
end
