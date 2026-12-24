module StateGraph
  # Raised when raw model output cannot be parsed or fails schema validation.
  class SchemaValidationError < Error
    attr_reader :raw_payload, :validation_error

    def initialize(message = nil, raw_payload: nil, validation_error: nil)
      @raw_payload = raw_payload
      @validation_error = validation_error
      super(message || validation_error&.message || "Schema validation failed")
    end
  end

  # Raised when StructuredNode exhausts all validation retry attempts.
  class ValidationExhaustedError < Error
    attr_reader :attempts, :last_error, :usage, :model, :provider, :finish_reason, :raw_content, :duration_ms

    def initialize(
      message = nil,
      attempts:,
      last_error:,
      usage:,
      model: nil,
      provider: nil,
      finish_reason: nil,
      raw_content: nil,
      duration_ms: 0
    )
      @attempts = attempts
      @last_error = last_error
      @usage = usage
      @model = model&.to_s
      @provider = provider&.to_s
      @finish_reason = finish_reason&.to_sym
      @raw_content = raw_content
      @duration_ms = duration_ms.to_i
      super(message || "Schema validation failed after #{attempts} attempts: #{last_error&.message}")
    end
  end
end
