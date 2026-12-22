require "spec_helper"

RSpec.describe StateGraph::Message do
  let(:tool) { StateGraph::Tool.new(name: "weather", description: "Gets weather") }
  let(:call) { StateGraph::ToolCall.new(id: "c1", name: "weather", arguments: { "city" => "Berlin" }) }
  let(:thinking) { StateGraph::Thinking.new(text: "Check Berlin", signature: "sig-1", provider: "anthropic") }

  it "builds :tool messages and assistant messages carrying tool_calls and thinking" do
    tool_msg = described_class.tool('{"temp":20}', tool_call_id: "c1")
    assistant_msg = described_class.assistant("", tool_calls: [ call ], thinking: thinking)

    expect([ tool_msg.role, tool_msg.tool_call_id, tool_msg.tool_calls? ]).to eq([ :tool, "c1", false ])
    expect([ assistant_msg.role, assistant_msg.tool_calls?, assistant_msg.thinking ]).to eq([ :assistant, true, thinking ])
  end

  it "enforces role-specific field invariants and unique tool_call IDs on Message and Response" do
    expect { described_class.new(role: :tool, content: "x") }.to raise_error(ArgumentError, /tool_call_id/)
    expect { described_class.new(role: :user, content: "x", tool_call_id: "c1") }.to raise_error(ArgumentError, /Only :tool/)
    expect { described_class.assistant("", tool_calls: [ call, call ]) }.to raise_error(ArgumentError, /Duplicate tool_call id/)
    expect { StateGraph::Response.new(content: "", tool_calls: [ call, call ]) }.to raise_error(ArgumentError, /Duplicate tool_call id/)
  end

  it "validates Request tools and tool_choice modes and specific tool names" do
    req_mode = StateGraph::Request.new(model: "m", messages: [ described_class.user("hi") ], tools: [ tool ], tool_choice: :required)
    req_tool = StateGraph::Request.new(model: "m", messages: [ described_class.user("hi") ], tools: [ tool ], tool_choice: tool)

    expect([ req_mode.tools.map(&:name), req_mode.tool_choice ]).to eq([ [ "weather" ], :required ])
    expect(req_tool.tool_choice).to eq("weather")
  end

  it "rejects duplicate tools, :required without tools, and undeclared tool_choice" do
    expect { StateGraph::Request.new(model: "m", messages: [], tools: [ tool, tool ]) }.to raise_error(StateGraph::ConfigurationError, /Duplicate/)
    expect { StateGraph::Request.new(model: "m", messages: [], tool_choice: :required) }.to raise_error(StateGraph::ConfigurationError, /requires at least one tool/)
    expect { StateGraph::Request.new(model: "m", messages: [], tools: [ tool ], tool_choice: "other") }.to raise_error(StateGraph::ConfigurationError, /does not match/)
  end

  it "preserves tool_calls and thinking in Response#to_message" do
    response = StateGraph::Response.new(content: "Checking", tool_calls: [ call ], thinking: thinking)
    message = response.to_message

    expect(response.tool_calls?).to be(true)
    expect([ message.role, message.content, message.tool_calls, message.thinking ]).to eq([ :assistant, "Checking", [ call ], thinking ])
  end

  it "scopes RunResult#thinking to current-run trace telemetry while State#thinking holds history" do
    state = StateGraph::State.new(messages: [ described_class.assistant("prior", thinking: thinking) ])
    trace_thinking = StateGraph::Thinking.new(text: "from trace", signature: "sig-2", provider: "openai")
    trace_step = StateGraph::TraceStep.new(step_number: 1, node_name: :agent, status: :completed, metadata: { thinking: trace_thinking })

    without_trace = StateGraph::RunResult.new(status: :completed, state: state, trace: [])
    with_trace = StateGraph::RunResult.new(status: :completed, state: state, trace: [ trace_step ])

    expect([ without_trace.thinking, with_trace.thinking, state.thinking ]).to eq([ [], [ trace_thinking ], [ thinking ] ])
  end
end
