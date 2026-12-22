require "spec_helper"

RSpec.describe StateGraph::StructuredNode, "#call" do
  let(:state_dto) { Data.define(:value) }
  let(:schema) do
    StateGraph::Schema.new(
      name: "answer",
      json_schema: { type: "object", required: [ "answer" ], properties: { answer: { type: "string" } } },
      parser: ->(payload) { payload.fetch(:answer) }
    )
  end
  let(:prompt_builder) do
    ->(_state) { StateGraph::Prompt.new(messages: [ StateGraph::Message.user("hi") ]) }
  end

  def build_node(adapter:, state_updater:, model: "m", schema: self.schema, **options)
    described_class.new(
      adapter: adapter, model: model, schema: schema, prompt_builder: prompt_builder,
      state_updater: state_updater, **options
    )
  end

  def usage_response(content)
    StateGraph::Response.new(content: content, usage: StateGraph::Usage.new(input_tokens: 10, output_tokens: 2))
  end

  it "retries when the payload violates the JSON Schema even if the parser would accept it" do
    adapter = StateGraph::Adapters::Scripted.new(responses: [ usage_response('{"answer":42}'), usage_response('{"answer":"ok"}') ])
    output = build_node(adapter: adapter, state_updater: ->(s, parsed, _r) { s.with(value: parsed) }).call(state_dto.new(value: nil))

    expect(output.state.value).to eq("ok")
    expect(output.metadata[:retries]).to eq(1)
    expect(adapter.requests.last.messages.last.content).to include("does not match JSON Schema")
  end

  it "does not spend another LLM call when state_updater raises SchemaValidationError" do
    adapter = StateGraph::Adapters::Scripted.new(responses: [ usage_response('{"answer":"ok"}'), usage_response('{"answer":"ok"}') ])
    updater = ->(_s, _p, _r) { raise StateGraph::SchemaValidationError, "domain rule" }

    expect { build_node(adapter: adapter, state_updater: updater).call(state_dto.new(value: nil)) }
      .to raise_error(StateGraph::SchemaValidationError, "domain rule")
    expect(adapter.requests.size).to eq(1)
  end

  it "enriches AdapterError with usage and attempts without mutating the original error" do
    original = StateGraph::AdapterError.new("provider down")
    adapter = StateGraph::Adapters::Scripted.new(responses: [ usage_response("not json"), original ])
    node = build_node(adapter: adapter, state_updater: ->(s, _p, _r) { s })

    expect { node.call(state_dto.new(value: nil)) }.to raise_error(StateGraph::AdapterError) do |err|
      expect([ err.usage, err.attempts, original.attempts ]).to eq([ StateGraph::Usage.new(input_tokens: 10, output_tokens: 2), 2, nil ])
    end
  end

  it "omits raw model output from metadata unless capture_raw is enabled" do
    updater = ->(s, _p, _r) { s }
    plain = build_node(adapter: StateGraph::Adapters::Scripted.new(responses: [ usage_response('{"answer":"a"}') ]), state_updater: updater)
    raw = build_node(adapter: StateGraph::Adapters::Scripted.new(responses: [ usage_response('{"answer":"a"}') ]), state_updater: updater, capture_raw: true)

    expect(plain.call(state_dto.new(value: nil)).metadata).not_to have_key(:raw_content)
    expect(raw.call(state_dto.new(value: nil)).metadata[:raw_content]).to eq('{"answer":"a"}')
  end

  it "lets Schema treat configured parser errors as retryable validation failures" do
    custom = Class.new(StandardError)
    lenient = StateGraph::Schema.new(
      name: "x", json_schema: { type: "object" }, parser_errors: [ custom ],
      parser: ->(_payload) { raise custom, "domain invalid" }
    )

    expect { lenient.parse({}) }.to raise_error(StateGraph::SchemaValidationError, /domain invalid/)
  end

  it "resolves dynamic model and schema callables per state and forwards max_output_tokens" do
    dynamic_state = Data.define(:tier, :allowed_values, :value)
    adapter = StateGraph::Adapters::Scripted.new(
      responses: [ StateGraph::Response.new(content: '{"answer":"gold"}', finish_reason: :stop, provider: "gemini") ]
    )
    dynamic_schema = ->(s) { StateGraph::Schema.new(name: "dyn", json_schema: { type: "object", properties: { answer: { enum: s.allowed_values } } }, parser: ->(p) { p[:answer] }) }
    node = build_node(adapter: adapter, model: ->(s) { s.tier == :fast ? "gemini-2.5-flash-lite" : "gemini-2.5-pro" },
                      schema: dynamic_schema, state_updater: ->(s, parsed, _r) { s.with(value: parsed) }, max_output_tokens: 256)

    output = node.call(dynamic_state.new(tier: :fast, allowed_values: [ "gold" ], value: nil))
    expect([ output.state.value, output.metadata[:provider], output.metadata[:finish_reason] ]).to eq([ "gold", "gemini", :stop ])
    expect([ adapter.requests.first.model, adapter.requests.first.schema_name, adapter.requests.first.max_output_tokens ]).to eq(
      [ "gemini-2.5-flash-lite", "dyn", 256 ]
    )
  end

  it "carries model, provider, finish_reason, duration_ms, and raw_content on ValidationExhaustedError" do
    adapter = StateGraph::Adapters::Scripted.new(
      responses: [ StateGraph::Response.new(content: "bad", model: "gemini-2.5-flash-lite", provider: "gemini", finish_reason: :max_tokens, duration_ms: 45) ]
    )
    node = build_node(adapter: adapter, state_updater: ->(s, _p, _r) { s }, max_retries: 0, capture_raw: true)

    expect { node.call(state_dto.new(value: nil)) }.to raise_error(StateGraph::ValidationExhaustedError) do |err|
      expect([ err.model, err.provider, err.finish_reason, err.raw_content ]).to eq([ "gemini-2.5-flash-lite", "gemini", :max_tokens, "bad" ])
    end
  end

  it "truncates oversized invalid responses and flags token-limit truncation on retries" do
    oversized = "x" * (described_class::MAX_CORRECTION_CONTENT_CHARS + 200)
    adapter = StateGraph::Adapters::Scripted.new(
      responses: [ StateGraph::Response.new(content: oversized, finish_reason: :max_tokens), usage_response('{"answer":"ok"}') ]
    )
    output = build_node(adapter: adapter, state_updater: ->(s, parsed, _r) { s.with(value: parsed) }).call(state_dto.new(value: nil))
    retry_messages = adapter.requests.last.messages

    expect(output.state.value).to eq("ok")
    expect(retry_messages[-2].content.length).to be < oversized.length
    expect(retry_messages.last.content).to include("truncated at the output token limit")
  end
end
