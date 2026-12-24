require_relative "trace_telemetry"

module StateGraph
  # Base error class for all StateGraph failures.
  class Error < StandardError; end

  # Raised when graph wiring, node contracts, or schema definitions are invalid.
  class ConfigurationError < Error; end
end

require_relative "errors/execution"
require_relative "errors/adapter"
require_relative "errors/validation"
require_relative "errors/checkpoint"
