require "securerandom"

module StateGraph
  # Immutable execution snapshot persisted after a completed graph step or human-in-the-loop interrupt.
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
    UNSET = Object.new.freeze
    private_constant :UNSET

    INTERRUPTED_METADATA_KEY = :__sg_interrupted__
    INTERRUPT_PAYLOAD_METADATA_KEY = :__sg_interrupt_payload__
    INTERRUPT_FRAME_METADATA_KEY = :__sg_interrupt_frame__
    PENDING_TARGETS_METADATA_KEY = :__sg_pending_targets__
    STRING_INTERRUPT_KEYS = {
      "__sg_interrupted__" => INTERRUPTED_METADATA_KEY,
      "__sg_interrupt_payload__" => INTERRUPT_PAYLOAD_METADATA_KEY,
      "__sg_interrupt_frame__" => INTERRUPT_FRAME_METADATA_KEY,
      "__sg_pending_targets__" => PENDING_TARGETS_METADATA_KEY
    }.freeze
    private_constant :STRING_INTERRUPT_KEYS

    def initialize(
      thread_id:,
      node_name:,
      next_node:,
      state:,
      checkpoint_id: SecureRandom.uuid,
      parent_id: nil,
      metadata: {},
      created_at: Clock.utc_now,
      interrupted: UNSET,
      interrupt_payload: UNSET,
      interrupt_frame: UNSET
    )
      thread_id = validate_required_string!(thread_id, :thread_id)
      checkpoint_id = validate_required_string!(checkpoint_id, :checkpoint_id)
      parent_id = validate_optional_string!(parent_id, :parent_id)
      raise ConfigurationError, "Checkpoint parent_id must not equal checkpoint_id" if !parent_id.nil? && parent_id == checkpoint_id
      node_name = validate_node_ref!(node_name, :node_name)
      next_node = validate_node_ref!(next_node, :next_node)
      state = Collection.deep_freeze(state)
      raise ConfigurationError, "Checkpoint metadata must be a Hash (got #{metadata.class})" unless metadata.is_a?(Hash)

      metadata = normalize_interrupt_metadata!(
        metadata,
        next_node: next_node,
        interrupted: interrupted,
        interrupt_payload: interrupt_payload,
        interrupt_frame: interrupt_frame
      )
      metadata = Collection.deep_freeze(metadata)
      raise ConfigurationError, "Checkpoint created_at must be a Time (got #{created_at.class})" unless created_at.is_a?(Time)

      created_at = created_at.getutc
      # Data.define's generated superclass accepts the 8 member keywords; RBS models Data without them.
      # steep:ignore:start
      super(
        thread_id: thread_id,
        checkpoint_id: checkpoint_id,
        parent_id: parent_id,
        node_name: node_name,
        next_node: next_node,
        state: state,
        metadata: metadata,
        created_at: created_at
      )
      # steep:ignore:end
    end

    def finished?
      next_node == StateGraph::FINISH
    end

    def interrupted?
      metadata[INTERRUPTED_METADATA_KEY] == true
    end

    def interrupt_payload
      interrupted? ? metadata[INTERRUPT_PAYLOAD_METADATA_KEY] : nil
    end

    # @api private
    def interrupt_frame
      interrupted? ? metadata[INTERRUPT_FRAME_METADATA_KEY] : nil
    end

    def pending_targets
      metadata[PENDING_TARGETS_METADATA_KEY]
    end

    def with(interrupted: UNSET, interrupt_payload: UNSET, interrupt_frame: UNSET, **kwargs)
      return self if interrupted.equal?(UNSET) && interrupt_payload.equal?(UNSET) && interrupt_frame.equal?(UNSET) && kwargs.empty?

      unknown = kwargs.keys - self.class.members
      unless unknown.empty?
        label = unknown.size > 1 ? "keywords" : "keyword"
        raise ArgumentError, "unknown #{label}: #{unknown.map(&:inspect).join(', ')}"
      end

      attrs = to_h.merge(kwargs)
      self.class.new(
        thread_id: attrs[:thread_id],
        checkpoint_id: attrs[:checkpoint_id],
        parent_id: attrs[:parent_id],
        node_name: attrs[:node_name],
        next_node: attrs[:next_node],
        state: attrs[:state],
        metadata: attrs[:metadata],
        created_at: attrs[:created_at],
        interrupted: interrupted,
        interrupt_payload: interrupt_payload,
        interrupt_frame: interrupt_frame
      )
    end

    private

    def normalize_interrupt_metadata!(metadata, next_node:, interrupted:, interrupt_payload:, interrupt_frame:)
      normalized = normalize_string_interrupt_keys(metadata)
      already_interrupted = normalized[INTERRUPTED_METADATA_KEY] == true

      if !interrupted.equal?(UNSET) && interrupted != true && interrupted != false
        raise ConfigurationError, "Checkpoint interrupted must be true or false"
      end

      effective_interrupted = interrupted.equal?(UNSET) ? already_interrupted : interrupted
      if (!interrupt_payload.equal?(UNSET) || !interrupt_frame.equal?(UNSET)) && !effective_interrupted
        raise ConfigurationError, "Checkpoint interrupt_payload requires interrupted: true"
      end

      if !interrupted.equal?(UNSET) || !interrupt_payload.equal?(UNSET) || !interrupt_frame.equal?(UNSET)
        merged = normalized.dup
        if effective_interrupted
          merged[INTERRUPTED_METADATA_KEY] = true
          if !interrupt_payload.equal?(UNSET)
            merged[INTERRUPT_PAYLOAD_METADATA_KEY] = interrupt_payload
          elsif !merged.key?(INTERRUPT_PAYLOAD_METADATA_KEY)
            merged[INTERRUPT_PAYLOAD_METADATA_KEY] = nil
          end
          unless interrupt_frame.equal?(UNSET)
            interrupt_frame.nil? ? merged.delete(INTERRUPT_FRAME_METADATA_KEY) : merged[INTERRUPT_FRAME_METADATA_KEY] = interrupt_frame
          end
        else
          merged.delete(INTERRUPTED_METADATA_KEY)
          merged.delete(INTERRUPT_PAYLOAD_METADATA_KEY)
          merged.delete(INTERRUPT_FRAME_METADATA_KEY)
        end
        normalized = merged
      end

      if normalized[INTERRUPTED_METADATA_KEY] == true && next_node == StateGraph::FINISH
        raise ConfigurationError, "Interrupted Checkpoint next_node cannot be FINISH"
      end

      normalized
    end

    def normalize_string_interrupt_keys(metadata)
      return metadata unless STRING_INTERRUPT_KEYS.keys.any? { |key| metadata.key?(key) }

      merged = metadata.dup
      STRING_INTERRUPT_KEYS.each do |str_key, sym_key|
        next unless merged.key?(str_key)

        val = merged.delete(str_key)
        merged[sym_key] = val unless merged.key?(sym_key)
      end
      merged
    end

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
