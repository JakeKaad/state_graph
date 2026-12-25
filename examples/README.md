# StateGraph Runnable Examples

All scripts in this directory run completely offline with zero external services or API keys required. Each example pairs a runnable `.rb` script with a companion `.md` walkthrough containing its rendered Mermaid flowchart and explanation.

Run any example from the repository root:

```bash
bundle exec ruby examples/draft_critic.rb
```

| Example | Walkthrough & Mermaid | Script | What It Demonstrates |
| :--- | :--- | :--- | :--- |
| Cyclic Draft / Critic / Revise | [`draft_critic.md`](draft_critic.md) | [`draft_critic.rb`](draft_critic.rb) | `StructuredNode` reflection retries, revision cycles, `around_step`/`observers`, and `Usage` token telemetry |
| ReAct Tool-Calling Loop | [`react_agent.md`](react_agent.md) | [`react_agent.rb`](react_agent.rb) | `Agent`, `Tool`, `ToolNode`, `ToolsCondition`, and redacted `Thinking` signature preservation |
| Durable Checkpointing & Time-Travel | [`checkpointing.md`](checkpointing.md) | [`checkpointing.rb`](checkpointing.rb) | Mid-flight crash recovery, chronological `Runner#history`, and time-travel forking |
| Human-in-the-Loop Interrupts & Resume | [`human_in_the_loop.md`](human_in_the_loop.md) | [`human_in_the_loop.rb`](human_in_the_loop.rb) | `StateGraph.interrupt`, frozen payload inspection, and `Runner#resume` with pattern matching |
| Parallel Fan-Out & Streaming | [`parallel_fan_out.md`](parallel_fan_out.md) | [`parallel_fan_out.rb`](parallel_fan_out.rb) | Dynamic `Send` fan-out, static parallel `Array` edges, `Reducer::APPEND`, `on_conflict:`, and `Runner#stream` |
| Custom Adapter (`STDOUT`) | [`custom_adapter.md`](custom_adapter.md) | [`custom_adapter.rb`](custom_adapter.rb) | Minimal `Adapters::Base` subclass logging prompts to `$stdout` inside a `StructuredNode` workflow |
