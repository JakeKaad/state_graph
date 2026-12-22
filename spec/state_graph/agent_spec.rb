require "spec_helper"

RSpec.describe StateGraph::Agent do
  let(:thinking) { StateGraph::Thinking.new(text: "Check weather", signature: "sig-a", provider: "anthropic") }
  let(:weather_tool) { StateGraph::Tool.new(name: "weather") { |args| { temp_c: 20, city: args["city"] } } }

  it "executes a single turn with static options and records usage and thinking telemetry" do
    usage = StateGraph::Usage.new(input_tokens: 10, output_tokens: 5)
    adapter = StateGraph::Adapters::Scripted.new(responses: [ StateGraph::Response.new(content: "Done", usage: usage, thinking: thinking, provider: "anthropic") ])
    agent = described_class.new(adapter: adapter, model: "claude-sonnet-4", tools: [ weather_tool ], system_instructions: "Be terse", tool_choice: :auto, temperature: 0.1, max_output_tokens: 256, cache: true)
    output = agent.call(StateGraph::State.new(messages: [ StateGraph::Message.user("Hi") ]))
    req = adapter.requests.first

    expect([ req.model, req.system_instructions, req.tool_choice, req.cache ]).to eq([ "claude-sonnet-4", [ "Be terse" ], :auto, true ])
    expect([ output.metadata[:usage], output.metadata[:thinking] ]).to eq([ usage, thinking ])
    expect(output.state.last_message.content).to eq("Done")
  end

  it "supports callable model and system_instructions with optional context" do
    adapter = StateGraph::Adapters::Scripted.new(responses: [ "ok" ])
    context = StateGraph::Context.new(step_number: 1, node_name: :agent, metadata: { tier: "fast" })
    agent = described_class.new(
      adapter: adapter,
      model: ->(_state, context:) { context.metadata[:tier] == "fast" ? "gemini-2.5-flash" : "claude-sonnet-4" },
      system_instructions: ->(state) { "Turns: #{state.messages.size}" }
    )
    agent.call(StateGraph::State.new(messages: [ StateGraph::Message.user("Hi") ]), context: context)

    expect([ adapter.requests.first.model, adapter.requests.first.system_instructions ]).to eq([ "gemini-2.5-flash", [ "Turns: 1" ] ])
  end

  it "supports custom messages_reader and state_updater and rejects non-State without them" do
    adapter = StateGraph::Adapters::Scripted.new(responses: [ "hi", "bye" ])
    default_agent = described_class.new(adapter: adapter, model: "m")
    custom_agent = described_class.new(adapter: adapter, model: "m", messages_reader: ->(s) { s[:log] }, state_updater: ->(s, resp) { s.merge(log: s[:log] + [ resp.to_message ]) })

    expect { default_agent.call({ log: [] }) }.to raise_error(StateGraph::ConfigurationError, /StateGraph::State/)
    expect(custom_agent.call({ log: [ StateGraph::Message.user("yo") ] }).state[:log].last.content).to eq("hi")
  end

  it "runs a full ReAct loop with StateGraph::State, ToolNode, and ToolsCondition" do
    calls = [ { id: "c1", name: "weather", arguments: { "city" => "Tokyo" } } ]
    adapter = StateGraph::Adapters::Scripted.new(responses: [ StateGraph::Message.assistant("", tool_calls: calls, thinking: thinking), "20C in Tokyo." ])
    graph = StateGraph::Graph.new(
      entry: :agent,
      nodes: { agent: described_class.new(adapter: adapter, model: "m", tools: [ weather_tool ]), tools: StateGraph::ToolNode.new(tools: [ weather_tool ]) },
      edges: { agent: { target: StateGraph::ToolsCondition, targets: [ :tools, StateGraph::FINISH ] }, tools: :agent }
    )
    result = StateGraph::Runner.new(graph: graph).call(StateGraph::State.new(messages: [ StateGraph::Message.user("Tokyo weather?") ]))

    expect([ result.completed?, result.state.last_message.content ]).to eq([ true, "20C in Tokyo." ])
    expect(result.thinking).to eq([ thinking ])
  end

  it "validates adapter, model, system_instructions, duplicate tools, and max_output_tokens" do
    adapter = StateGraph::Adapters::Scripted.new
    expect { described_class.new(adapter: "bad", model: "m") }.to raise_error(StateGraph::ConfigurationError, /#complete/)
    expect { described_class.new(adapter: adapter, model: " ") }.to raise_error(StateGraph::ConfigurationError, /model/)
    expect { described_class.new(adapter: adapter, model: "m", tools: [ weather_tool, weather_tool ]) }.to raise_error(StateGraph::ConfigurationError, /Duplicate/)
    expect { described_class.new(adapter: adapter, model: "m", system_instructions: 123) }.to raise_error(StateGraph::ConfigurationError, /system_instructions/)
  end

  it "validates and normalizes tool_choice eagerly and rejects blank resolved callable models" do
    adapter = StateGraph::Adapters::Scripted.new(responses: [ "ok" ])
    agent = described_class.new(adapter: adapter, model: "m", tools: [ weather_tool ], tool_choice: weather_tool)
    blank_model_agent = described_class.new(adapter: adapter, model: ->(_) { "  " })

    expect(agent.tool_choice).to eq("weather")
    expect { described_class.new(adapter: adapter, model: "m", tool_choice: :required) }.to raise_error(StateGraph::ConfigurationError, /requires at least one tool/)
    expect { described_class.new(adapter: adapter, model: "m", tools: [ weather_tool ], tool_choice: "other") }.to raise_error(StateGraph::ConfigurationError, /does not match/)
    expect { blank_model_agent.call(StateGraph::State.new) }.to raise_error(StateGraph::ConfigurationError, /resolved model/)
  end

  it "fails fast before calling the adapter when state_updater is missing for custom state" do
    adapter = StateGraph::Adapters::Scripted.new(responses: [ "should-not-run" ])
    agent = described_class.new(adapter: adapter, model: "m", messages_reader: ->(s) { s[:log] })

    expect { agent.call({ log: [ StateGraph::Message.user("hi") ] }) }.to raise_error(StateGraph::ConfigurationError, /state_updater/)
    expect(adapter.requests).to be_empty
  end
end
