module StateGraph
  # Immutable, self-validating directed edge connecting a source node to a static or conditional target.
  class Edge
    ALLOWED_OPTION_KEYS = [ :target, :targets ].freeze

    attr_reader :source, :target, :targets

    def self.coerce(source, value)
      if value.is_a?(self)
        if value.source != source
          raise ConfigurationError, "Edge key '#{source.inspect}' does not match Edge#source '#{value.source.inspect}'"
        end

        return value
      end

      if value.is_a?(Hash)
        unknown_keys = value.keys - ALLOWED_OPTION_KEYS
        if unknown_keys.any?
          raise ConfigurationError, "Unknown Edge options for '#{source.inspect}': #{unknown_keys.inspect}"
        end
        raise ConfigurationError, "Edge hash for '#{source.inspect}' must include :target" unless value.key?(:target)

        return new(source: source, target: value[:target], targets: value[:targets])
      end

      new(source: source, target: value)
    end

    def initialize(source:, target:, targets: nil)
      @source = validate_source!(source)
      @target = validate_target!(target, @source)
      @targets = validate_targets!(targets, @source)
      @allowed_targets = build_allowed_targets(@targets)
      freeze
    end

    def conditional?
      target.respond_to?(:call)
    end

    def fan_out?
      target.is_a?(Array)
    end

    def validate_against!(nodes)
      raise ConfigurationError, "Edge source '#{source.inspect}' does not exist in nodes" unless nodes.key?(source)
      if conditional?
        allowed_targets.each_key do |declared|
          next if declared == StateGraph::FINISH || nodes.key?(declared)

          raise ConfigurationError,
                "Declared edge target '#{declared.inspect}' for '#{source.inspect}' does not exist in nodes"
        end
        return
      end

      if fan_out?
        target.each do |dest|
          next if nodes.key?(dest)

          raise ConfigurationError, "Edge target '#{dest.inspect}' for '#{source.inspect}' does not exist in nodes"
        end
        return
      end

      return if target == StateGraph::FINISH || nodes.key?(target)

      raise ConfigurationError, "Edge target '#{target.inspect}' for '#{source.inspect}' does not exist in nodes"
    end

    def resolve(state, nodes:, context: nil)
      if fan_out?
        target.each do |dest|
          next if nodes.key?(dest)

          raise ConfigurationError, "Edge from '#{source.inspect}' resolved to unknown target '#{dest.inspect}'"
        end
        return target
      end

      if conditional?
        raw = Callable.call_with_optional_context(target, state, context)
        return resolve_conditional_output(raw, nodes)
      end

      return StateGraph::FINISH if target == StateGraph::FINISH
      return target if nodes.key?(target)

      raise ConfigurationError, "Edge from '#{source.inspect}' resolved to unknown target '#{target.inspect}'"
    end

    def ==(other)
      other.is_a?(Edge) && source == other.source && target == other.target && targets == other.targets
    end
    alias eql? ==

    def hash
      [ self.class, source, target, targets ].hash
    end

    private

    attr_reader :allowed_targets

    def validate_source!(source)
      case source
      when Symbol
        raise ConfigurationError, "Edge source must be a non-empty Symbol or String" if source.to_s.strip.empty?
        raise ConfigurationError, "Edge source cannot be FINISH" if source == StateGraph::FINISH

        source
      when String
        raise ConfigurationError, "Edge source must be a non-empty Symbol or String" if source.strip.empty?

        source.dup.freeze
      else
        raise ConfigurationError, "Edge source must be a non-empty Symbol or String"
      end
    end

    def validate_target!(target, edge_source)
      return target if target == StateGraph::FINISH || target.respond_to?(:call)
      return target if target.is_a?(Symbol) && !target.to_s.strip.empty?
      return target.dup.freeze if target.is_a?(String) && !target.strip.empty?
      return validate_fan_out_target!(target, edge_source) if target.is_a?(Array)

      raise ConfigurationError, "Edge target for '#{edge_source.inspect}' must be a node key, Array, FINISH, or #call"
    end

    def validate_fan_out_target!(target, edge_source)
      if target.empty?
        raise ConfigurationError, "Edge fan-out Array for '#{edge_source.inspect}' must be non-empty"
      end

      target.map do |entry|
        resolved = validate_static_target!(entry, edge_source)
        if resolved == StateGraph::FINISH
          raise ConfigurationError, "Edge fan-out Array for '#{edge_source.inspect}' cannot contain FINISH"
        end

        resolved
      end.uniq.freeze
    end

    def validate_targets!(targets, edge_source)
      return nil if targets.nil?

      unless conditional?
        raise ConfigurationError, "Edge targets for '#{edge_source.inspect}' can only be declared on conditional edges"
      end

      case targets
      when Array
        if targets.empty?
          raise ConfigurationError, "Edge targets for '#{edge_source.inspect}' must be a non-empty Array or Hash"
        end

        targets.map { |entry| validate_static_target!(entry, edge_source) }.uniq.freeze
      when Hash
        if targets.empty?
          raise ConfigurationError, "Edge targets for '#{edge_source.inspect}' must be a non-empty Array or Hash"
        end

        # @type var normalized: Hash[Symbol | String, Symbol | String]
        normalized = {}
        targets.each do |label, dest|
          normalized[validate_label!(label, edge_source)] = validate_static_target!(dest, edge_source)
        end
        normalized.freeze
      else
        raise ConfigurationError, "Edge targets for '#{edge_source.inspect}' must be a non-empty Array or Hash"
      end
    end

    def validate_static_target!(value, edge_source)
      return value if value == StateGraph::FINISH
      return value if value.is_a?(Symbol) && !value.to_s.strip.empty?
      return value.dup.freeze if value.is_a?(String) && !value.strip.empty?

      raise ConfigurationError, "Declared edge target '#{value.inspect}' for '#{edge_source.inspect}' must be a node key or FINISH"
    end

    def validate_label!(label, edge_source)
      case label
      when Symbol
        if label.to_s.strip.empty? || label == StateGraph::FINISH
          raise ConfigurationError, "Edge target label '#{label.inspect}' for '#{edge_source.inspect}' must be a non-empty Symbol or String"
        end

        label
      when String
        if label.strip.empty?
          raise ConfigurationError, "Edge target label '#{label.inspect}' for '#{edge_source.inspect}' must be a non-empty Symbol or String"
        end

        label.dup.freeze
      else
        raise ConfigurationError, "Edge target label '#{label.inspect}' for '#{edge_source.inspect}' must be a non-empty Symbol or String"
      end
    end

    def build_allowed_targets(validated_targets)
      # @type var allowed: Hash[Symbol | String, bool]
      allowed = {}
      case validated_targets
      when Array
        validated_targets.each { |dest| allowed[dest] = true }
      when Hash
        validated_targets.each_value { |dest| allowed[dest] = true }
      end
      allowed.freeze
    end

    def resolve_conditional_output(raw, nodes)
      return validate_send!(raw, nodes) if raw.is_a?(Send)
      return resolve_fan_out_output(raw, nodes) if raw.is_a?(Array)

      resolved = resolve_declared_target(raw)
      return StateGraph::FINISH if resolved == StateGraph::FINISH
      return resolved if nodes.key?(resolved)

      raise ConfigurationError, "Edge from '#{source.inspect}' resolved to unknown target '#{resolved.inspect}'"
    end

    def resolve_fan_out_output(raw, nodes)
      raise ConfigurationError, "Edge from '#{source.inspect}' returned an empty fan-out Array" if raw.empty?

      raw.map do |entry|
        if entry.is_a?(Send)
          validate_send!(entry, nodes)
        else
          resolved = resolve_declared_target(entry)
          if resolved == StateGraph::FINISH
            raise ConfigurationError, "Edge from '#{source.inspect}': FINISH cannot appear inside a fan-out Array"
          end
          unless nodes.key?(resolved)
            raise ConfigurationError, "Edge from '#{source.inspect}' resolved to unknown target '#{resolved.inspect}'"
          end

          resolved
        end
      end.freeze
    end

    def validate_send!(send_directive, nodes)
      dest = send_directive.node_name
      unless nodes.key?(dest)
        raise ConfigurationError, "Edge from '#{source.inspect}' sent to unknown target '#{dest.inspect}'"
      end
      if !targets.nil? && !allowed_targets.key?(dest)
        raise ConfigurationError, "Edge from '#{source.inspect}' sent to undeclared target '#{dest.inspect}'"
      end

      send_directive
    end

    def resolve_declared_target(raw)
      case targets
      when Hash
        return targets.fetch(raw) if targets.key?(raw)

        raise ConfigurationError, "Edge from '#{source.inspect}' resolved to undeclared target '#{raw.inspect}'"
      when Array
        return raw if allowed_targets.key?(raw)

        raise ConfigurationError, "Edge from '#{source.inspect}' resolved to undeclared target '#{raw.inspect}'"
      else
        raw
      end
    end
  end
end
