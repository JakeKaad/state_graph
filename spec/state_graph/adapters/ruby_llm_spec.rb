require "spec_helper"

RSpec.describe StateGraph::Adapters::RubyLLM do
  let(:fake_chat_class) do
    Struct.new(:instructions, :temperature, :max_output_tokens, :schema, :caching_enabled, :caching_options, :fallbacks_config, :added_messages, :tools_config, :tool_options_config, :response_to_return) do
      def with_instructions(text, append: false, cache_until_here: false)
        instructions << [ text, append, cache_until_here ]
        self
      end

      def with_temperature(value)
        self.temperature = value
        self
      end

      def with_max_output_tokens(value)
        self.max_output_tokens = value
        self
      end

      def with_schema(payload)
        self.schema = payload
        self
      end

      def with_tools(*tools)
        self.tools_config = tools
        self
      end

      def with_tool_options(**options)
        self.tool_options_config = options
        self
      end

      def with_caching(options = true)
        self.caching_enabled = true
        self.caching_options = options
        self
      end

      def with_fallbacks(*models, drop_unsupported: false)
        self.fallbacks_config = { models: models, drop_unsupported: drop_unsupported }
        self
      end

      def add_message(**attrs)
        added_messages << attrs
        self
      end

      def generate
        response_to_return
      end
    end
  end

  let(:raw_message) do
    tokens_class = Struct.new(:input, :output, :cache_read, :cache_write, keyword_init: true)
    message_class = Struct.new(:content, :parsed, :model_id, :tokens, :finish_reason, :provider, keyword_init: true)
    message_class.new(
      content: '{"channel":"email","body":"Hello"}',
      parsed: { "channel" => "email", "body" => "Hello" },
      model_id: "claude-sonnet-4",
      tokens: tokens_class.new(input: 120, output: 35, cache_read: 90, cache_write: 10),
      finish_reason: :stop,
      provider: "anthropic"
    )
  end

  let(:chat) { fake_chat_class.new([], nil, nil, nil, false, nil, nil, [], nil, nil, raw_message) }

  let(:sample_request) do
    StateGraph::Request.new(
      model: "claude-sonnet-4",
      system_instructions: [ "Persona", "Rules" ],
      messages: [ StateGraph::Message.user("Draft step") ],
      json_schema: { type: "object" },
      schema_name: "next_step",
      max_output_tokens: 512,
      cache: true,
      temperature: 0.2
    )
  end

  it "translates Request into RubyLLM::Chat calls and normalizes Response and Usage" do
    adapter = described_class.new(
      chat_factory: ->(_req) { chat },
      fallbacks: [ "gemini-2.5-flash-lite" ],
      drop_unsupported: true,
      cache_options: { ttl: "1h" }
    )
    response = adapter.complete(sample_request)

    expect(chat.instructions).to eq([ [ "Persona", false, false ], [ "Rules", true, { ttl: "1h" } ] ])
    expect([ chat.max_output_tokens, chat.caching_options ]).to eq([ 512, { ttl: "1h" } ])
    expect(chat.schema).to eq({ name: "next_step", schema: { type: "object" }, strict: true })
    expect(chat.fallbacks_config).to eq({ models: [ "gemini-2.5-flash-lite" ], drop_unsupported: true })
  end

  it "normalizes finish_reason, provider, and Usage from raw_message" do
    response = described_class.new(chat_factory: ->(_req) { chat }).complete(sample_request)

    expect([ response.parsed, response.finish_reason, response.provider ]).to eq(
      [ { "channel" => "email", "body" => "Hello" }, :stop, "anthropic" ]
    )
    expect(response.usage).to eq(
      StateGraph::Usage.new(input_tokens: 120, output_tokens: 35, cache_read_tokens: 90, cache_write_tokens: 10)
    )
  end

  it "returns nil parsed and zero Usage when JSON parsing fails or tokens are nil" do
    malformed = Object.new
    malformed.define_singleton_method(:content) { "{not-json" }
    malformed.define_singleton_method(:model_id) { nil }
    malformed.define_singleton_method(:tokens) { nil }
    malformed.define_singleton_method(:parsed) { raise JSON::ParserError, "unexpected token" }

    bad_chat = fake_chat_class.new([], nil, nil, nil, false, nil, nil, [], nil, nil, malformed)
    response = described_class.new(chat_factory: ->(_req) { bad_chat }).complete(sample_request)

    expect(response.content).to eq("{not-json")
    expect(response.parsed).to be_nil
    expect(response.usage).to eq(StateGraph::Usage.new)
  end

  it "wraps underlying provider exceptions in AdapterError with retryable classification" do
    failing_adapter = described_class.new(chat_factory: ->(_req) { raise IOError, "timeout" })
    request = StateGraph::Request.new(model: "claude-sonnet-4", messages: [ StateGraph::Message.user("hi") ])

    expect { failing_adapter.complete(request) }.to raise_error(StateGraph::AdapterError, /timeout/) do |err|
      expect(err.cause_error).to be_a(IOError)
      expect(err.retryable?).to be(false)
    end
  end

  it "marks transient RubyLLM errors as retryable with HTTP status code" do
    require "ruby_llm"
    http_response = Struct.new(:status, :body).new(429, "rate limited")
    failing_adapter = described_class.new(
      chat_factory: ->(_req) { raise ::RubyLLM::RateLimitError.new(response: http_response) }
    )
    request = StateGraph::Request.new(model: "gemini-2.5-flash-lite", messages: [ StateGraph::Message.user("hi") ])

    expect { failing_adapter.complete(request) }.to raise_error(StateGraph::AdapterError) do |err|
      expect(err.retryable?).to be(true)
      expect(err.status_code).to eq(429)
    end
  end

  it "delegates chat creation to an injected RubyLLM context when provided" do
    captured = nil
    fake_chat = chat
    fake_context = Object.new
    fake_context.define_singleton_method(:chat) do |**kwargs|
      captured = kwargs
      fake_chat
    end

    described_class.new(context: fake_context, provider: :gemini, assume_model_exists: true).complete(sample_request)

    expect(captured).to eq({ model: "claude-sonnet-4", provider: :gemini, assume_model_exists: true })
  end

  it "serializes structured Hash content to JSON rather than Ruby inspect syntax" do
    structured = raw_message.dup.tap { |msg| msg.content = { "action" => "wait", "wait_hours" => 24 } }
    structured_chat = fake_chat_class.new([], nil, nil, nil, false, nil, nil, [], nil, nil, structured)

    response = described_class.new(chat_factory: ->(_req) { structured_chat }).complete(sample_request)

    expect(JSON.parse(response.content)).to eq({ "action" => "wait", "wait_hours" => 24 })
  end

  it "classifies timeout errors, wrapped causes, and retryable HTTP status codes as transient" do
    require "net/http"
    timeout_adapter = described_class.new(chat_factory: ->(_req) { raise Net::ReadTimeout, "read timed out" })
    status_err = Class.new(StandardError) { define_method(:response) { Struct.new(:status).new(503) } }.new("unavailable")
    status_adapter = described_class.new(chat_factory: ->(_req) { raise status_err })

    expect { timeout_adapter.complete(sample_request) }.to raise_error(StateGraph::AdapterError) { |e| expect(e).to be_retryable }
    expect { status_adapter.complete(sample_request) }.to raise_error(StateGraph::AdapterError) { |e| expect(e.retryable? && e.status_code == 503).to be(true) }
  end

  it "configures a real RubyLLM::Chat instance cleanly with Gemini schema and empty fallbacks" do
    require "ruby_llm"
    allow(::RubyLLM::Models).to receive(:find).and_return(::RubyLLM::Model.default("gemini-2.5-flash-lite", "gemini"))
    context = ::RubyLLM.context { |c| c.gemini_api_key = "test-key" }
    schema = {
      "type" => "object", "additionalProperties" => false, "required" => %w[action channel],
      "properties" => { "action" => { "type" => "string", "enum" => %w[draft_step wait] }, "channel" => { "type" => %w[string null], "enum" => [ "email", nil ] } }
    }
    request = StateGraph::Request.new(model: "gemini-2.5-flash-lite", system_instructions: %w[Persona Rules], messages: [ StateGraph::Message.user("Evaluate") ],
                                      json_schema: schema, schema_name: "next_step_decision", cache: true, temperature: 0.3, max_output_tokens: 1024)
    chat = described_class.new(context: context, provider: :gemini, assume_model_exists: true, fallbacks: [], drop_unsupported: true).send(:prepare_call, request)
    payload = chat.provider.protocol_for(chat.model).new(chat.provider, chat.model).send(:render_payload, chat.messages, tools: {}, temperature: chat.temperature, model: chat.model, max_output_tokens: chat.max_output_tokens, schema: chat.schema, caching: chat.caching)

    expect([ chat.model_id, chat.fallbacks, payload.dig(:generationConfig, :responseMimeType) ]).to eq([ "gemini-2.5-flash-lite", [], "application/json" ])
    expect(payload.dig(:generationConfig, :responseJsonSchema, "properties", "channel", "enum")).to eq([ "email", nil ])
  end

  it "supports configurable strict: false and passes through pre-wrapped schema hashes" do
    described_class.new(chat_factory: ->(_req) { chat }, strict: false).complete(sample_request)
    expect(chat.schema).to eq({ name: "next_step", schema: { type: "object" }, strict: false })

    wrapped = { name: "custom", schema: { type: "object" }, strict: false }
    wrapped_request = sample_request.with(json_schema: wrapped)
    described_class.new(chat_factory: ->(_req) { chat }, strict: true).complete(wrapped_request)
    expect(chat.schema).to eq(wrapped)
  end

  it "translates tools, tool_choice, outgoing tool_calls, :tool messages, and calls chat.generate" do
    tool = StateGraph::Tool.new(name: "weather", description: "Gets weather", parameters: { "type" => "object" })
    thinking = StateGraph::Thinking.new(text: "Check weather", signature: "sig-a", provider: "anthropic", model: "claude-sonnet-4")
    assistant_msg = StateGraph::Message.assistant("", tool_calls: [ { id: "c1", name: "weather", arguments: { "city" => "NY" }, metadata: { thought_signature: "gsig" } } ], thinking: thinking)
    request = StateGraph::Request.new(model: "claude-sonnet-4", messages: [ StateGraph::Message.user("Weather?"), assistant_msg, StateGraph::Message.tool('{"temp":70}', tool_call_id: "c1") ], tools: [ tool ], tool_choice: "weather")

    described_class.new(chat_factory: ->(_req) { chat }).complete(request)

    expect(chat.tools_config.map(&:qualified_name)).to eq([ "weather" ])
    expect(chat.tool_options_config).to eq({ choice: "weather" })
    expect(chat.added_messages[1][:tool_calls]["c1"]).to eq({ id: "c1", name: "weather", arguments: { "city" => "NY" }, thought_signature: "gsig" })
    expect(chat.added_messages[2]).to eq({ role: :tool, content: '{"temp":70}', tool_call_id: "c1" })
  end

  it "extracts tool_calls, malformed_arguments, and Thinking (including Gemini thought_signature fallback)" do
    raw_call = Struct.new(:id, :name, :arguments, :thought_signature, :malformed_arguments, keyword_init: true) do
      def malformed_arguments? = !malformed_arguments.nil?
    end
    raw_thinking = Struct.new(:text, :signature, keyword_init: true).new(text: "Think", signature: nil)
    raw_with_tools = Struct.new(:content, :parsed, :model_id, :tokens, :finish_reason, :provider, :tool_calls, :thinking, :raw_reasoning, keyword_init: true).new(
      content: "", parsed: nil, model_id: "gemini-2.5-flash", tokens: nil, finish_reason: :tool_calls, provider: "gemini",
      tool_calls: [ raw_call.new(id: "g1", name: "calc", arguments: {}, thought_signature: "gem-sig", malformed_arguments: "{bad") ],
      thinking: raw_thinking, raw_reasoning: nil
    )
    tool_chat = fake_chat_class.new([], nil, nil, nil, false, nil, nil, [], nil, nil, raw_with_tools)

    response = described_class.new(chat_factory: ->(_req) { tool_chat }).complete(StateGraph::Request.new(model: "gemini-2.5-flash", messages: [ StateGraph::Message.user("hi") ]))

    expect(response.tool_calls.first.metadata).to eq({ thought_signature: "gem-sig", malformed_arguments: "{bad" })
    expect([ response.thinking.text, response.thinking.signature, response.thinking.provider ]).to eq([ "Think", "gem-sig", "gemini" ])
  end

  it "renders real RubyLLM::Chat wire payloads for Anthropic tools and signed thinking replay" do
    require "ruby_llm"
    allow(::RubyLLM::Models).to receive(:find).and_return(::RubyLLM::Model.default("claude-sonnet-4", "anthropic"))
    context = ::RubyLLM.context { |c| c.anthropic_api_key = "test-key" }
    tool = StateGraph::Tool.new(name: "weather", description: "Weather", parameters: { "type" => "object", "properties" => {} })
    thinking = StateGraph::Thinking.new(text: "Plan", signature: "ant-sig", provider: "anthropic", model: "claude-sonnet-4", raw_blocks: { "anthropic" => [ { "type" => "thinking", "thinking" => "Plan", "signature" => "ant-sig" } ] })
    msgs = [ StateGraph::Message.user("Hi"), StateGraph::Message.assistant("", tool_calls: [ { id: "uuid-1", name: "weather", metadata: { provider_call_id: "toolu_orig" } } ], thinking: thinking), StateGraph::Message.tool("sunny", tool_call_id: "uuid-1") ]
    request = StateGraph::Request.new(model: "claude-sonnet-4", messages: msgs, tools: [ tool ], tool_choice: :required)
    built = described_class.new(context: context, provider: :anthropic, assume_model_exists: true).send(:prepare_call, request)
    preprocessed = built.send(:preprocessed_messages)
    payload = built.provider.protocol_for(built.model).new(built.provider, built.model).send(:render_payload, preprocessed, tools: built.tools, temperature: built.temperature, model: built.model, tool_prefs: built.tool_prefs)

    expect(payload[:tools].first[:name]).to eq("weather")
    expect(payload[:messages][1][:content].first["signature"]).to eq("ant-sig")
    expect([ payload[:messages][1][:content].last[:id], payload[:messages][2][:content].first[:tool_use_id] ]).to eq([ "toolu_orig", "toolu_orig" ])
  end

  it "renders real RubyLLM::Chat wire payloads for OpenAI Responses tools and encrypted reasoning replay" do
    require "ruby_llm"
    allow(::RubyLLM::Models).to receive(:find).and_return(::RubyLLM::Model.default("gpt-5", "openai"))
    chat_instance = ::RubyLLM.context { |c| c.openai_api_key = "test-key" }.chat(model: "gpt-5", provider: :openai, protocol: :responses, assume_model_exists: true)
    tool = StateGraph::Tool.new(name: "weather", description: "Weather", parameters: { "type" => "object", "properties" => {} })
    thinking = StateGraph::Thinking.new(text: "Summary", signature: "enc-xyz", provider: "openai", model: "gpt-5")
    msgs = [ StateGraph::Message.user("Hi"), StateGraph::Message.assistant("", tool_calls: [ { id: "c1", name: "weather" } ], thinking: thinking), StateGraph::Message.tool("sunny", tool_call_id: "c1") ]
    request = StateGraph::Request.new(model: "gpt-5", messages: msgs, tools: [ tool ], tool_choice: "weather")
    built = described_class.new(chat_factory: ->(_req) { chat_instance }).send(:prepare_call, request)
    preprocessed = built.send(:preprocessed_messages)
    payload = built.provider.protocol_for(built.model).new(built.provider, built.model).send(:render_payload, preprocessed, tools: built.tools, temperature: built.temperature, model: built.model, tool_prefs: built.tool_prefs)

    expect(payload[:tools].first[:name]).to eq("weather")
    expect(payload[:input].any? { |item| item[:type] == "reasoning" && item[:encrypted_content] == "enc-xyz" }).to be(true)
    expect(payload[:input].any? { |item| item[:type] == "function_call" && item[:name] == "weather" }).to be(true)
  end

  it "renders real RubyLLM::Chat wire payloads for Gemini tools, functionCall, functionResponse, and thoughtSignature" do
    require "ruby_llm"
    allow(::RubyLLM::Models).to receive(:find).and_return(::RubyLLM::Model.default("gemini-2.5-flash", "gemini"))
    context = ::RubyLLM.context { |c| c.gemini_api_key = "test-key" }
    tool = StateGraph::Tool.new(name: "weather", description: "Weather", parameters: { "type" => "object", "properties" => {} })
    msgs = [ StateGraph::Message.user("Hi"), StateGraph::Message.assistant("", tool_calls: [ { id: "c1", name: "weather", arguments: { "city" => "LA" }, metadata: { thought_signature: "gem-sig" } } ]), StateGraph::Message.tool('{"temp":75}', tool_call_id: "c1") ]
    request = StateGraph::Request.new(model: "gemini-2.5-flash", messages: msgs, tools: [ tool ], tool_choice: :required)
    built = described_class.new(context: context, provider: :gemini, assume_model_exists: true).send(:prepare_call, request)
    preprocessed = built.send(:preprocessed_messages)
    payload = built.provider.protocol_for(built.model).new(built.provider, built.model).send(:render_payload, preprocessed, tools: built.tools, temperature: built.temperature, model: built.model, tool_prefs: built.tool_prefs)

    expect(payload[:tools].first[:functionDeclarations].first[:name]).to eq("weather")
    expect(payload.dig(:toolConfig, :functionCallingConfig, :mode)).to eq("any")
    expect(payload[:contents][1][:parts].first[:thoughtSignature]).to eq("gem-sig")
    expect(payload[:contents][2][:parts].first[:functionResponse][:name]).to eq("weather")
  end

  it "preserves provider_call_id, prefers usage entry model, and keeps Array raw_reasoning" do
    require "ruby_llm"
    raw_call = ::RubyLLM::ToolCall.new(id: nil, provider_call_id: "call_orig", name: "lookup", arguments: { "q" => "x" })
    usage_entry = ::RubyLLM::Accounting::Usage::Entry.new(operation: :chat, provider: "anthropic", model: "claude-sonnet-4", status: :succeeded)
    raw_msg = ::RubyLLM::Message.new(role: :assistant, content: "", model: "claude-sonnet-4-20250514", tool_calls: [ raw_call ], thinking: { text: nil, signature: "opaque" }, raw_reasoning: [ { "type" => "reasoning.text" } ], usage_entries: [ usage_entry ])
    tool_chat = fake_chat_class.new([], nil, nil, nil, false, nil, nil, [], nil, nil, raw_msg)
    response = described_class.new(chat_factory: ->(_req) { tool_chat }).complete(StateGraph::Request.new(model: "claude-sonnet-4", messages: [ StateGraph::Message.user("hi") ]))

    expect([ response.tool_calls.first.id, response.tool_calls.first.metadata[:provider_call_id] ]).to eq([ "call_orig", "call_orig" ])
    expect([ response.thinking.model, response.thinking.signature, response.thinking.raw_blocks ]).to eq([ "claude-sonnet-4", "opaque", [ { "type" => "reasoning.text" } ] ])
  end

  it "strips foreign provider thinking signatures during RubyLLM preprocessing" do
    require "ruby_llm"
    allow(::RubyLLM::Models).to receive(:find).and_return(::RubyLLM::Model.default("gpt-5", "openai"))
    chat_instance = ::RubyLLM.context { |c| c.openai_api_key = "test-key" }.chat(model: "gpt-5", provider: :openai, protocol: :responses, assume_model_exists: true)
    thinking = StateGraph::Thinking.new(text: "Plan", signature: "ant-sig", provider: "anthropic", model: "claude-sonnet-4")
    msgs = [ StateGraph::Message.user("Hi"), StateGraph::Message.assistant("", tool_calls: [ { id: "c1", name: "weather" } ], thinking: thinking), StateGraph::Message.tool("sunny", tool_call_id: "c1") ]
    request = StateGraph::Request.new(model: "gpt-5", messages: msgs)
    built = described_class.new(chat_factory: ->(_req) { chat_instance }).send(:prepare_call, request)
    payload = built.provider.protocol_for(built.model).new(built.provider, built.model).send(:render_payload, built.send(:preprocessed_messages), tools: built.tools, temperature: built.temperature, model: built.model, tool_prefs: built.tool_prefs)

    expect(payload[:input].any? { |item| item[:type] == "reasoning" }).to be(false)
  end

  it "exposes standardized RubyLLM capability subclasses with private business logic" do
    pairs = [
      [ described_class::Thinking, StateGraph::Adapters::Thinking ],
      [ described_class::Tools, StateGraph::Adapters::Tools ],
      [ described_class::Usage, StateGraph::Adapters::Usage ],
      [ described_class::Errors, StateGraph::Adapters::Errors ]
    ]

    expect(pairs.all? { |sub, base| sub < base }).to be(true)
    expect(pairs.flat_map { |sub, _base| sub.public_instance_methods(false) }).to be_empty
  end

  it "subclasses RubyLLM::Tool when loaded and exposes background? on the fallback bridge" do
    require "ruby_llm"
    tool = StateGraph::Tool.new(name: "weather", description: "Weather", parameters: { "type" => "object" })
    request = StateGraph::Request.new(model: "claude-sonnet-4", messages: [ StateGraph::Message.user("hi") ], tools: [ tool ])
    described_class.new(chat_factory: ->(_req) { chat }).complete(request)
    bridged = chat.tools_config.first
    fallback = described_class::Tools.const_get(:ToolDefinitionBridge).new(name: "t", description: "d", parameters_schema: nil)

    expect(bridged).to be_a(::RubyLLM::Tool)
    expect([ bridged.background?, bridged.deferred?, fallback.background? ]).to eq([ false, false, false ])
  end
end
