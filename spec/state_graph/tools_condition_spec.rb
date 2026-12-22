require "spec_helper"

RSpec.describe StateGraph::ToolsCondition do
  it "routes assistant messages with tool_calls to :tools and others to FINISH via class .call" do
    call = StateGraph::ToolCall.new(id: "c1", name: "lookup")
    with_tools = StateGraph::State.new(messages: [ StateGraph::Message.assistant("", tool_calls: [ call ]) ])
    final = StateGraph::State.new(messages: [ StateGraph::Message.assistant("All set") ])

    expect(described_class.call(with_tools)).to eq(:tools)
    expect(described_class.call(final)).to eq(StateGraph::FINISH)
  end

  it "supports custom tools_node, end_node, and messages_reader" do
    router = described_class.new(tools_node: :exec_tools, end_node: :summarize, messages_reader: ->(s) { s[:log] })
    call = StateGraph::ToolCall.new(id: "c1", name: "lookup")

    expect(router.call({ log: [ StateGraph::Message.assistant("", tool_calls: [ call ]) ] })).to eq(:exec_tools)
    expect(router.call({ log: [ StateGraph::Message.user("hi") ] })).to eq(:summarize)
  end

  it "raises ConfigurationError on non-State inputs (wrapped as RoutingError by Runner)" do
    graph = StateGraph::Graph.new(
      entry: :agent,
      nodes: { agent: ->(_) { { unexpected: true } }, tools: ->(s) { s } },
      edges: { agent: { target: described_class, targets: [ :tools, StateGraph::FINISH ] } }
    )

    expect { StateGraph::Runner.new(graph: graph).call({}) }.to raise_error(StateGraph::RoutingError) do |err|
      expect(err.cause).to be_a(StateGraph::ConfigurationError)
    end
  end

  it "drives a cyclic ReAct loop with Agent, Scripted adapter, error recovery, and Mermaid export" do
    thinking = StateGraph::Thinking.new(text: "Need weather", signature: "sig-react", provider: "anthropic")
    weather = StateGraph::Tool.new(name: "weather") { |args| { temp_c: 21, city: args["city"] } }
    calls = [ { id: "c1", name: "unknown" }, { id: "c2", name: "weather", arguments: { "city" => "Paris" } } ]
    adapter = StateGraph::Adapters::Scripted.new(responses: [ StateGraph::Message.assistant("", tool_calls: calls, thinking: thinking), "It is 21C in Paris." ])
    graph = StateGraph::Graph.new(
      entry: :agent,
      nodes: { agent: StateGraph::Agent.new(adapter: adapter, model: "m", tools: [ weather ]), tools: StateGraph::ToolNode.new(tools: [ weather ]) },
      edges: { agent: { target: described_class, targets: [ :tools, StateGraph::FINISH ] }, tools: :agent }
    )
    result = StateGraph::Runner.new(graph: graph).call(StateGraph::State.new(messages: [ StateGraph::Message.user("Paris weather?") ]))

    expect([ result.completed?, result.state.last_message.content ]).to eq([ true, "It is 21C in Paris." ])
    expect([ result.thinking, graph.to_mermaid.include?("agent") ]).to eq([ [ thinking ], true ])
  end

  it "halts infinite tool-call loops at graph max_steps" do
    call = StateGraph::ToolCall.new(id: "c1", name: "ping")
    adapter = StateGraph::Adapters::Scripted.new(responses: Array.new(5) { call })
    graph = StateGraph::Graph.new(
      entry: :agent,
      nodes: { agent: StateGraph::Agent.new(adapter: adapter, model: "m"), tools: StateGraph::ToolNode.new(tools: { ping: ->(_) { "pong" } }) },
      edges: { agent: { target: described_class, targets: [ :tools, StateGraph::FINISH ] }, tools: :agent },
      max_steps: 3
    )

    expect { StateGraph::Runner.new(graph: graph).call(StateGraph::State.new(messages: [ StateGraph::Message.user("loop") ])) }.to raise_error(StateGraph::MaxStepsExceededError)
  end

  it "rejects non-Message entries from messages_reader and invalid constructor options" do
    router = described_class.new(messages_reader: ->(s) { s[:log] })

    expect { router.call({ log: [ { role: :assistant } ] }) }.to raise_error(StateGraph::ConfigurationError, /StateGraph::Message/)
    expect { described_class.new(tools_node: " ") }.to raise_error(StateGraph::ConfigurationError, /tools_node/)
    expect { described_class.new(end_node: 123) }.to raise_error(StateGraph::ConfigurationError, /end_node/)
    expect { described_class.new(messages_reader: "bad") }.to raise_error(StateGraph::ConfigurationError, /#call/)
  end
end
