require "json"

module StateGraph
  module Adapters
    # Thread-safe deterministic in-memory adapter for unit tests and offline graph verification.
    class Scripted < Base
      def initialize(responses: [])
        @queue = Collection.wrap(responses).dup
        @recorded_requests = []
        @mutex = Mutex.new
      end

      def requests
        mutex.synchronize { recorded_requests.dup.freeze }
      end

      protected

      def prepare_call(request)
        mutex.synchronize do
          recorded_requests << request
          raise AdapterError, "Scripted adapter exhausted with no remaining responses" if queue.empty?

          queue.shift
        end
      end

      def perform_call(entry, request)
        resolved = entry.respond_to?(:call) ? entry.call(request) : entry
        raise resolved if resolved.is_a?(Exception)

        resolved
      end

      def normalize_response(raw_response, request:, duration_ms:)
        case raw_response
        when Response
          raw_response.duration_ms.zero? && duration_ms.positive? ? raw_response.with(duration_ms: duration_ms) : raw_response
        when Message
          unless raw_response.role == :assistant
            raise AdapterError, "Scripted Message responses must have role :assistant (got :#{raw_response.role})"
          end

          Response.new(
            content: raw_response.content,
            tool_calls: raw_response.tool_calls,
            thinking: raw_response.thinking,
            model: request.model,
            duration_ms: duration_ms,
            finish_reason: raw_response.tool_calls? ? :tool_calls : :stop
          )
        when ToolCall
          Response.new(
            content: "",
            tool_calls: [ raw_response ],
            model: request.model,
            duration_ms: duration_ms,
            finish_reason: :tool_calls
          )
        when Array
          unless raw_response.any? && raw_response.all?(ToolCall)
            raise AdapterError, "Unsupported scripted response type: Array"
          end

          Response.new(
            content: "",
            tool_calls: raw_response,
            model: request.model,
            duration_ms: duration_ms,
            finish_reason: :tool_calls
          )
        when Hash
          Response.new(
            content: JSON.generate(raw_response),
            parsed: raw_response,
            model: request.model,
            duration_ms: duration_ms
          )
        when String
          Response.new(content: raw_response, model: request.model, duration_ms: duration_ms)
        else
          raise AdapterError, "Unsupported scripted response type: #{raw_response.class}"
        end
      end

      private

      attr_reader :queue, :recorded_requests, :mutex
    end
  end
end
