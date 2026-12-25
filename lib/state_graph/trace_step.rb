module StateGraph
  # Immutable execution telemetry record emitted for each visited graph node.
  TraceStep = Data.define(
    :step_number,
    :node_name,
    :status,
    :next_node,
    :duration_ms,
    :metadata,
    :error_class,
    :error_message,
    :started_at,
    :finished_at
  )

  class TraceStep
    def initialize(
      step_number:,
      node_name:,
      status:,
      next_node: nil,
      duration_ms: 0,
      metadata: {},
      error_class: nil,
      error_message: nil,
      started_at: nil,
      finished_at: nil
    )
      duration_ms = duration_ms.to_i
      metadata = Collection.deep_freeze(metadata)
      started_at = normalize_timestamp!(started_at, :started_at)
      finished_at = normalize_timestamp!(finished_at, :finished_at)
      super
    end

    private

    def normalize_timestamp!(value, field)
      return nil if value.nil?
      return value.getutc if value.is_a?(Time)

      raise ConfigurationError, "TraceStep #{field} must be a Time or nil"
    end
  end
end
