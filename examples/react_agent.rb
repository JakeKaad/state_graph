# Walkthrough & Mermaid diagram: examples/react_agent.md
# Run: bundle exec ruby examples/react_agent.rb

require "state_graph"

weather_tool = StateGraph::Tool.new(
  name: "get_weather",
  description: "Returns current weather for a city",
  parameters: {
    "type" => "object",
    "properties" => { "city" => { "type" => "string" } },
    "required" => [ "city" ]
  }
) { |args| { city: args["city"], temp_c: 22, condition: "sunny" } }

# Swap this for StateGraph::Adapters::RubyLLM.new to call a live provider via ruby_llm ~> 2.0.
adapter = StateGraph::Adapters::Scripted.new(
  responses: [
    StateGraph::Response.new(
      content: "",
      model: "claude-sonnet-4",
      provider: "anthropic",
      finish_reason: :tool_calls,
      tool_calls: [ StateGraph::ToolCall.new(id: "call_1", name: "get_weather", arguments: { "city" => "Tokyo" }) ],
      thinking: StateGraph::Thinking.new(
        text: "I should look up Tokyo's current weather.",
        signature: "opaque-provider-signature",
        provider: "anthropic",
        model: "claude-sonnet-4"
      ),
      usage: StateGraph::Usage.new(input_tokens: 50, output_tokens: 20)
    ),
    StateGraph::Response.new(
      content: "It is currently 22°C and sunny in Tokyo.",
      model: "claude-sonnet-4",
      provider: "anthropic",
      finish_reason: :stop,
      usage: StateGraph::Usage.new(input_tokens: 85, output_tokens: 12)
    )
  ]
)

agent = StateGraph::Agent.new(
  adapter: adapter,
  model: "claude-sonnet-4",
  system_instructions: "You are a concise weather assistant.",
  tools: [ weather_tool ]
)

graph = StateGraph::Graph.new(
  entry: :agent,
  nodes: { agent: agent, tools: StateGraph::ToolNode.new(tools: [ weather_tool ]) },
  edges: {
    agent: { target: StateGraph::ToolsCondition, targets: [ :tools, StateGraph::FINISH ] },
    tools: :agent
  }
)

initial_state = StateGraph::State.new(messages: [ StateGraph::Message.user("Weather in Tokyo?") ])
result = StateGraph::Runner.new(graph: graph).call(initial_state)

puts graph.to_mermaid(direction: "TD")
puts "Answer: #{result.state.last_message.content}"
puts "Provider: #{result.thinking.first.provider}"
puts "Thinking inspect: #{result.thinking.first.inspect}"
puts "Total tokens: #{result.total_usage.total_tokens}"
