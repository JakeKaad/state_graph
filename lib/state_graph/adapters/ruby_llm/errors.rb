module StateGraph
  module Adapters
    class RubyLLM < Base
      # RubyLLM error classifier mapping transient transport errors and HTTP statuses.
      class Errors < Adapters::Errors
        TRANSIENT_ERROR_CLASS_NAMES = %w[
          RubyLLM::RateLimitError
          RubyLLM::OverloadedError
          RubyLLM::ServiceUnavailableError
          RubyLLM::ServerError
          RubyLLM::ConnectionError
          Faraday::TimeoutError
          Faraday::ConnectionFailed
          Net::ReadTimeout
          Net::OpenTimeout
          Timeout::Error
          IO::TimeoutError
          Errno::ECONNRESET
        ].freeze
        RETRYABLE_STATUS_CODES = [ 408, 429, 500, 502, 503, 504, 529 ].freeze

        private

        def classify_error(error)
          # @type var err: untyped
          err = error
          # @type var response: untyped
          response = err.respond_to?(:response) ? err.response : nil
          status_code = response.respond_to?(:status) ? response.status : nil
          transient_class = [ err, err.cause ].compact.any? do |candidate|
            candidate.class.ancestors.any? { |klass| TRANSIENT_ERROR_CLASS_NAMES.include?(klass.name) }
          end
          retryable = transient_class || RETRYABLE_STATUS_CODES.include?(status_code)
          { retryable: retryable, status_code: status_code }
        end
      end
    end
  end
end
