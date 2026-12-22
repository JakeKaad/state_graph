require "spec_helper"

RSpec.describe StateGraph::Adapters::Base do
  let(:sample_request) { StateGraph::Request.new(model: "test-model", messages: [ StateGraph::Message.user("hi") ]) }

  let(:custom_adapter_class) do
    Class.new(described_class) do
      def self.name
        "ExampleHTTPAdapter"
      end

      attr_reader :calls

      def initialize(responder:)
        @responder = responder
        @calls = []
      end

      protected

      def prepare_call(request)
        calls << :prepare_call
        { model: request.model }
      end

      def perform_call(prepared, _request)
        calls << :perform_call
        @responder.call(prepared)
      end

      def normalize_response(raw, request:, duration_ms:)
        calls << :normalize_response
        StateGraph::Response.new(content: raw.fetch(:text), model: request.model, duration_ms: duration_ms)
      end
    end
  end

  it "runs prepare_call, perform_call, and normalize_response in order with timing" do
    adapter = custom_adapter_class.new(responder: ->(_payload) { { text: "ok" } })
    response = adapter.complete(sample_request)

    expect(adapter.calls).to eq([ :prepare_call, :perform_call, :normalize_response ])
    expect(response.content).to eq("ok")
    expect(response.duration_ms).to be >= 0
  end

  it "wraps StandardError in AdapterError including the adapter name and preserves AdapterError" do
    failing = custom_adapter_class.new(responder: ->(_) { raise IOError, "socket closed" })

    expect { failing.complete(sample_request) }.to raise_error(
      StateGraph::AdapterError, /ExampleHTTPAdapter completion failed: socket closed/
    ) do |err|
      expect(err.cause_error).to be_a(IOError)
    end

    passthrough = custom_adapter_class.new(responder: ->(_) { raise StateGraph::AdapterError, "explicit" })
    expect { passthrough.complete(sample_request) }.to raise_error(StateGraph::AdapterError, "explicit")
  end

  it "raises NotImplementedError when hooks are omitted" do
    expect { described_class.new.complete(sample_request) }.to raise_error(
      NotImplementedError, /must implement #prepare_call/
    )
  end
end
