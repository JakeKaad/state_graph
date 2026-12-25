# ReAct Tool-Calling Loop & Reasoning Signatures

Demonstrates `StateGraph::Agent`, `Tool`, `ToolNode`, and `ToolsCondition` in a cyclic tool-calling loop while preserving provider reasoning signatures across turns. Swap the scripted adapter for `StateGraph::Adapters::RubyLLM.new` to run live.

**Runnable script:** [`react_agent.rb`](react_agent.rb) · **Run:** `bundle exec ruby examples/react_agent.rb`

## Graph Topology

```mermaid
flowchart TD
  __start__(["START"])
  agent["agent"]
  tools["tools"]
  __finish__(["FINISH"])
  __start__ --> agent
  agent -.->|"conditional"| tools
  agent -.->|"conditional"| __finish__
  tools --> agent
```

## How It Works

1. **Immutable message history:** `StateGraph::State` holds the ordered conversation messages across agent and tool turns.
2. **Agent emits tool call + thinking:** `:agent` (`StateGraph::Agent`) calls the adapter with `weather_tool` (`StateGraph::Tool`). On turn 1, the response includes a `ToolCall` (`get_weather` for `"Tokyo"`) and a `StateGraph::Thinking` block carrying an opaque reasoning `signature`.
3. **Conditional routing to tools:** `StateGraph::ToolsCondition` detects pending `tool_calls` on the latest assistant message and routes to `:tools` (`StateGraph::ToolNode`), which executes `get_weather`, serializes the `Hash` result as a `:tool` message, and loops back to `:agent`.
4. **Signature preservation & redaction:** `:agent` replays the prior turn (preserving `tool_calls` and the reasoning `signature` for Anthropic, OpenAI, and Gemini), receives the final answer, and routes to `StateGraph::FINISH`. Calling `#inspect` on `result.thinking.first` automatically masks `signature=[REDACTED]`.

## Expected Output

*(Printed after the Mermaid diagram above.)*

```text
Answer: It is currently 22°C and sunny in Tokyo.
Provider: anthropic
Thinking inspect: #<data StateGraph::Thinking text="I should look up Tokyo's current weather.", signature=[REDACTED], provider="anthropic", model="claude-sonnet-4", raw_blocks=nil>
Total tokens: 167
```
