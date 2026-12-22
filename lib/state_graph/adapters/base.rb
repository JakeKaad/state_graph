module StateGraph
  module Adapters
    # Template Method base class for LLM provider adapters.
    #
    # Subclasses implement three focused hooks:
    #   1. #prepare_call(request)                           -> provider-specific client/payload
    #   2. #perform_call(prepared, request)                 -> raw provider response
    #   3. #normalize_response(raw, request:, duration_ms:) -> StateGraph::Response
    #
    # Consumers who prefer a 1-method duck type can instead implement #complete(request) directly.
    class Base
      CAPABILITY_BASES = {
        Thinking: Thinking,
        Tools: Tools,
        Usage: Usage,
        Errors: Errors
      }.freeze

      def complete(request)
        started_at = StateGraph::Clock.monotonic_ms
        prepared = prepare_call(request)
        raw_response = perform_call(prepared, request)
        normalize_response(raw_response, request: request, duration_ms: StateGraph::Clock.elapsed_ms_since(started_at))
      rescue StateGraph::AdapterError, StateGraph::ConfigurationError
        raise
      rescue StandardError => e
        details = classify_error(e)
        raise StateGraph::AdapterError.new(
          "#{adapter_name} completion failed: #{e.message}",
          cause_error: e,
          retryable: details[:retryable],
          status_code: details[:status_code]
        )
      end

      protected

      def thinking_adapter
        resolve_capability(:Thinking)
      end

      def tools_adapter
        resolve_capability(:Tools)
      end

      def usage_adapter
        resolve_capability(:Usage)
      end

      def errors_adapter
        resolve_capability(:Errors)
      end

      def classify_error(error)
        errors_adapter.classify(error)
      end

      def prepare_call(_request)
        raise NotImplementedError, "#{self.class} must implement #prepare_call(request)"
      end

      def perform_call(_prepared, _request)
        raise NotImplementedError, "#{self.class} must implement #perform_call(prepared, request)"
      end

      def normalize_response(_raw_response, request:, duration_ms:)
        raise NotImplementedError, "#{self.class} must implement #normalize_response(raw_response, request:, duration_ms:)"
      end

      def adapter_name
        self.class.name&.split("::")&.last || "Adapter"
      end

      private

      def resolve_capability(const_name)
        base_class = CAPABILITY_BASES.fetch(const_name)
        klass = lookup_capability_class(const_name, base_class)
        klass.new(adapter: self)
      end

      def lookup_capability_class(const_name, base_class)
        self.class.ancestors.each do |ancestor|
          break if ancestor == Base
          next unless ancestor.is_a?(Class) && ancestor.const_defined?(const_name, false)

          candidate = ancestor.const_get(const_name, false)
          if candidate.is_a?(Class) && candidate <= base_class
            return candidate
          end

          raise StateGraph::ConfigurationError,
                "#{ancestor}::#{const_name} must inherit from #{base_class}"
        end

        base_class
      end
    end
  end
end
