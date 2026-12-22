module StateGraph
  module Adapters
    # Base capability codec for classifying provider exceptions into retry metadata.
    # Doubles as a Null Object when an adapter does not define its own ::Errors subclass.
    class Errors
      DEFAULT_RESULT = { retryable: false, status_code: nil }.freeze

      def initialize(adapter:)
        @adapter = adapter
        freeze
      end

      def classify(error)
        normalize_result(classify_error(error))
      end

      private

      attr_reader :adapter

      def classify_error(_error)
        DEFAULT_RESULT
      end

      def normalize_result(result)
        unless result.is_a?(Hash)
          raise ArgumentError, "Adapter error classifier must return a Hash (got #{result.class})"
        end

        attrs = StateGraph::Collection.symbolize_keys(result)
        status = attrs[:status_code]
        {
          retryable: !!attrs[:retryable],
          status_code: status.nil? ? nil : status.to_i
        }.freeze
      end
    end
  end
end
