require "spec_helper"

RSpec.describe StateGraph::Adapters do
  let(:request) { StateGraph::Request.new(model: "m", messages: [ StateGraph::Message.user("hi") ]) }

  let(:minimal_adapter) do
    Class.new(StateGraph::Adapters::Base) do
      def prepare_call(_req) = {}
      def perform_call(_prepared, _req) = { text: "ok" }
      def normalize_response(raw, request:, duration_ms:) = StateGraph::Response.new(content: raw[:text], model: request.model, duration_ms: duration_ms)
    end.new.freeze
  end

  it "returns frozen Null Objects when an adapter defines no capability subclasses" do
    expect(minimal_adapter.send(:thinking_adapter)).to be_instance_of(StateGraph::Adapters::Thinking).and be_frozen
    expect(minimal_adapter.send(:tools_adapter)).to be_instance_of(StateGraph::Adapters::Tools).and be_frozen
    expect(minimal_adapter.send(:usage_adapter)).to be_instance_of(StateGraph::Adapters::Usage).and be_frozen
    expect(minimal_adapter.send(:errors_adapter)).to be_instance_of(StateGraph::Adapters::Errors).and be_frozen
  end

  it "no-ops cleanly and returns standardized defaults on Null Object codecs" do
    target = {}
    tool_calls = minimal_adapter.send(:tools_adapter).decode_calls({}, request: request)
    usage = minimal_adapter.send(:usage_adapter).decode({}, request: request)
    errors = minimal_adapter.send(:errors_adapter).classify(RuntimeError.new("boom"))

    expect(minimal_adapter.send(:thinking_adapter).encode(StateGraph::Thinking.new(text: "x"), target: target, request: request)).to equal(target)
    expect([ minimal_adapter.send(:thinking_adapter).decode({}, request: request), tool_calls, tool_calls.frozen? ]).to eq([ nil, [], true ])
    expect([ usage, errors, errors.frozen? ]).to eq([ StateGraph::Usage.new, { retryable: false, status_code: nil }, true ])
  end

  it "coerces subclass outputs for Thinking, Tools, Usage, and Errors" do
    custom_class = Class.new(StateGraph::Adapters::Base) do
      const_set(:Thinking, Class.new(StateGraph::Adapters::Thinking) { private def decode_thinking(raw, **) = { text: raw[:thought] } })
      const_set(:Tools, Class.new(StateGraph::Adapters::Tools) { private def decode_tool_calls(raw, **) = raw[:calls] })
      const_set(:Usage, Class.new(StateGraph::Adapters::Usage) { private def decode_usage(raw, **) = raw[:usage] })
      const_set(:Errors, Class.new(StateGraph::Adapters::Errors) { private def classify_error(_err) = { "retryable" => true, "status_code" => "429" } })
    end
    adapter = custom_class.new

    expect(adapter.send(:thinking_adapter).decode({ thought: "plan" }, request: request)).to eq(StateGraph::Thinking.new(text: "plan"))
    expect(adapter.send(:tools_adapter).decode_calls({ calls: [ { id: "c1", name: "ping" } ] }, request: request).first).to be_a(StateGraph::ToolCall)
    expect(adapter.send(:usage_adapter).decode({ usage: { "input_tokens" => 5, output_tokens: 3 } }, request: request).total_tokens).to eq(8)
    expect(adapter.send(:errors_adapter).classify(RuntimeError.new("429"))).to eq({ retryable: true, status_code: 429 })
  end

  it "rejects invalid return types from Usage and Errors capability hooks" do
    bad_usage = Class.new(StateGraph::Adapters::Usage) { private def decode_usage(_raw, **) = "bad" }.new(adapter: minimal_adapter)
    bad_errors = Class.new(StateGraph::Adapters::Errors) { private def classify_error(_err) = "bad" }.new(adapter: minimal_adapter)

    expect { bad_usage.decode({}, request: request) }.to raise_error(ArgumentError, /StateGraph::Usage/)
    expect { bad_errors.classify(RuntimeError.new) }.to raise_error(ArgumentError, /Hash/)
  end

  it "inherits parent capability subclasses and allows selective overrides" do
    parent = Class.new(StateGraph::Adapters::Base) do
      const_set(:Thinking, Class.new(StateGraph::Adapters::Thinking) { private def decode_thinking(*) = { text: "parent" } })
      const_set(:Errors, Class.new(StateGraph::Adapters::Errors) { private def classify_error(_) = { retryable: true, status_code: 503 } })
      def prepare_call(_req) = {}
      def perform_call(_p, _req) = raise IOError, "transient"
      def normalize_response(*); end
    end
    child = Class.new(parent) do
      const_set(:Thinking, Class.new(StateGraph::Adapters::Thinking) { private def decode_thinking(*) = { text: "child" } })
    end

    expect(child.new.send(:thinking_adapter).decode({}, request: request).text).to eq("child")
    expect { child.new.complete(request) }.to raise_error(StateGraph::AdapterError) { |e| expect([ e.retryable?, e.status_code ]).to eq([ true, 503 ]) }
  end

  it "raises ConfigurationError directly when a nested capability does not inherit its base class" do
    bad_adapter = Class.new(StateGraph::Adapters::Base) do
      const_set(:Thinking, Class.new)
      def prepare_call(_req) = thinking_adapter
      def perform_call(*); end
      def normalize_response(*); end
    end.new

    expect { bad_adapter.complete(request) }.to raise_error(StateGraph::ConfigurationError, /must inherit from StateGraph::Adapters::Thinking/)
  end
end
