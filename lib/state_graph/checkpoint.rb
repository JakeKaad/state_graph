require "securerandom"

module StateGraph
  # Immutable execution snapshot persisted after a completed, routed graph step.
  Checkpoint = Data.define(
    :thread_id,
    :checkpoint_id,
    :parent_id,
    :node_name,
    :next_node,
    :state,
    :metadata,
    :created_at
  )

  class Checkpoint
    def initialize(
      thread_id:,
      node_name:,
      next_node:,
      state:,
      checkpoint_id: SecureRandom.uuid,
      parent_id: nil,
      metadata: {},
      created_at: Clock.utc_now
    )
      thread_id = validate_required_string!(thread_id, :thread_id)
      checkpoint_id = validate_required_string!(checkpoint_id, :checkpoint_id)
      parent_id = validate_optional_string!(parent_id, :parent_id)
      raise ConfigurationError, "Checkpoint parent_id must not equal checkpoint_id" if !parent_id.nil? && parent_id == checkpoint_id
      node_name = validate_node_ref!(node_name, :node_name)
      next_node = validate_node_ref!(next_node, :next_node)
      state = Collection.deep_freeze(state)
      raise ConfigurationError, "Checkpoint metadata must be a Hash (got #{metadata.class})" unless metadata.is_a?(Hash)

      metadata = Collection.deep_freeze(metadata)
      raise ConfigurationError, "Checkpoint created_at must be a Time (got #{created_at.class})" unless created_at.is_a?(Time)

      created_at = created_at.getutc
      super
    end

    def finished?
      next_node == StateGraph::FINISH
    end

    private

    def validate_required_string!(value, field)
      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigurationError, "Checkpoint #{field} must be a non-blank String"
      end

      value.frozen? ? value : value.dup.freeze
    end

    def validate_optional_string!(value, field)
      return nil if value.nil?

      unless value.is_a?(String) && !value.strip.empty?
        raise ConfigurationError, "Checkpoint #{field} must be a non-blank String or nil"
      end

      value.frozen? ? value : value.dup.freeze
    end

    def validate_node_ref!(value, field)
      valid_type = value.is_a?(Symbol) || value.is_a?(String)
      unless valid_type && !value.to_s.strip.empty?
        raise ConfigurationError, "Checkpoint #{field} must be a non-blank Symbol or String"
      end

      value.is_a?(String) && !value.frozen? ? value.dup.freeze : value
    end
  end
end
