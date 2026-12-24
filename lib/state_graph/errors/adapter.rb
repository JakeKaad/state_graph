module StateGraph
  # Raised by LLM transport adapters when a provider request fails.
  class AdapterError < Error
    attr_reader :cause_error, :retryable, :status_code, :usage, :attempts

    def initialize(message = nil, cause_error: nil, usage: nil, retryable: false, status_code: nil, attempts: nil)
      @cause_error = cause_error
      @usage = usage
      @retryable = !!retryable
      @status_code = status_code
      @attempts = attempts&.to_i
      super(message || cause_error&.message || "LLM adapter request failed")
    end

    def retryable?
      retryable
    end

    def with_context(usage: self.usage, attempts: self.attempts)
      self.class.new(
        message,
        cause_error: cause_error,
        usage: usage,
        retryable: retryable?,
        status_code: status_code,
        attempts: attempts
      )
    end
  end
end
