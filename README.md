# StateGraph

[![Gem Version](https://img.shields.io/gem/v/state_graph)](https://rubygems.org/gems/state_graph) [![CI](https://github.com/JakeKaad/state_graph/actions/workflows/ci.yml/badge.svg)](https://github.com/JakeKaad/state_graph/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A pure-Ruby state graph engine for AI agents and multi-step workflows. Build explicit, immutable, testable workflows in plain Ruby with zero mandatory runtime dependencies, no metaclass DSLs, and full RBS type signatures included.

## Quick Example

State is any immutable object (`Data.define`), nodes are plain `#call` callables, and edges are symbols or lambdas:

```ruby
require "state_graph"

Tweet = Data.define(:topic, :text, :published)

graph = StateGraph::Graph.new(
  entry: :write,
  nodes: {
    write: ->(t) { t.with(text: "Just shipped #{t.topic}!") },
    add_hashtags: ->(t) { t.with(text: "#{t.text} #ruby") },
    publish: ->(t) { t.with(published: true) }
  },
  edges: {
    write: ->(t) { t.text.include?("#") ? :publish : :add_hashtags },
    add_hashtags: :publish,
    publish: StateGraph::FINISH
  }
)

result = StateGraph::Runner.new(graph: graph).call(
  Tweet.new(topic: "StateGraph", text: "", published: false)
)

result.state.text      # => "Just shipped StateGraph! #ruby"
result.state.published # => true
```

`Graph.new` coerces and validates `:entry`, `:nodes`, and `:edges` into self-validating POROs automatically.

<details>
<summary>Explicit PORO style (<code>Entry</code>, <code>Node</code>, <code>Edge</code>)</summary>

```ruby
require "state_graph"

Tweet = Data.define(:topic, :text, :published)

write = StateGraph::Node.new(name: :write, handler: ->(tweet) { tweet.with(text: "Just shipped #{tweet.topic}!") })
add_hashtags = StateGraph::Node.new(name: :add_hashtags, handler: ->(tweet) { tweet.with(text: "#{tweet.text} #ruby") })
publish = StateGraph::Node.new(name: :publish, handler: ->(tweet) { tweet.with(published: true) })

graph = StateGraph::Graph.new(
  entry: StateGraph::Entry.new(node_name: :write),
  nodes: [ write, add_hashtags, publish ],
  edges: [
    StateGraph::Edge.new(source: :write, target: ->(tweet) { tweet.text.include?("#") ? :publish : :add_hashtags }),
    StateGraph::Edge.new(source: :add_hashtags, target: :publish),
    StateGraph::Edge.new(source: :publish, target: StateGraph::FINISH)
  ]
)

result = StateGraph::Runner.new(graph: graph).call(Tweet.new(topic: "StateGraph", text: "", published: false))
result.state.text      # => "Just shipped StateGraph! #ruby"
result.state.published # => true
```

Each PORO validates itself on construction (`StateGraph::ConfigurationError` on invalid names, handlers, or targets) before `Graph` checks connections between them.

</details>

## Why StateGraph?

- **Zero forced DSL:** Plain Ruby `#call` callables and immutable `Data.define` state objects.
- **Built for LLM & ReAct loops:** First-class cyclic routing, tool execution, and reasoning signature preservation across Claude, GPT, and Gemini.
- **Schema validation with reflection retries:** Automatically feeds JSON Schema validation errors back to the model up to `max_retries`.
- **Durable checkpoints & human-in-the-loop:** Pluggable `MemorySaver`, `Postgres`, and `Redis` checkpointers with time-travel history plus native `interrupt` / `resume`.
- **Streaming & parallel fan-out:** Lazy `Enumerator` token and step streaming, parallel `Send` branches, and configurable `Reducer` conflict policies.
- **Zero framework lock-in & offline testing:** Zero runtime dependencies with lazy optional `ruby_llm`, `pg`, and `redis`, plus built-in offline `Adapters::Scripted`.

## Installation

Requires Ruby `>= 3.3.0` (tested on Ruby `3.3`, `3.4`, and `4.0`).

```ruby
# Gemfile
gem "state_graph", "~> 0.2"

# Optional: live LLM provider calls via StateGraph::Adapters::RubyLLM
gem "ruby_llm", "~> 2.0", require: false

# Optional: durable PostgreSQL or Redis checkpointing
gem "pg", "~> 1.1", require: false
gem "redis", "~> 5.0", require: false
```

Or install directly:

```bash
gem install state_graph
```

Jump to: [Routing & Mermaid](#conditional-target-maps--mermaid-export) · [Structured Outputs](#structured-outputs--reflection-retries) · [ReAct & Tools](#runnable-example-react-tool-calling-loop--reasoning-signatures) · [Checkpointing](#checkpointing--time-travel-history) · [Human-in-the-Loop](#human-in-the-loop-interrupts--resume) · [Streaming & Fan-Out](#streaming--parallel-fan-out) · [Adapters](#adapters) · [Telemetry & Errors](#hooks-observers--error-telemetry) · [Examples](examples/)

## Conditional Target Maps & Mermaid Export

Conditional edges accept an optional `targets:` declaration (either an `Array` of allowed destination nodes or a strict `Hash` `path_map` mapping branch keys to destination nodes). `Graph.new` validates declared targets up front, `Edge#resolve` rejects undeclared runtime return values, and `graph.to_mermaid` renders the topology:

```ruby
graph = StateGraph::Graph.new(
  entry: :draft,
  nodes: { draft: draft_node, review: review_node, publish: publish_node },
  edges: {
    draft: :review,
    review: {
      target: ->(state) { state.approved? ? :approved : :revise },
      targets: { approved: :publish, revise: :draft }
    },
    publish: StateGraph::FINISH
  }
)

puts graph.to_mermaid(direction: "TD")
```

Output rendered natively by GitHub:

```mermaid
flowchart TD
  __start__(["START"])
  draft["draft"]
  review["review"]
  publish["publish"]
  __finish__(["FINISH"])
  __start__ --> draft
  draft --> review
  review -.->|"approved"| publish
  review -.->|"revise"| draft
  publish --> __finish__
```

With a `Hash` `targets:`, routers must return a declared branch key (`:approved` or `:revise`); with an `Array` `targets:`, routers must return a declared destination node (or `StateGraph::FINISH` if listed).

## Structured Outputs & Reflection Retries

`StateGraph::Schema` pairs a JSON Schema `Hash` with any Ruby `#call` parser (returning your domain value object). It parses raw JSON first, falls back to fenced ```` ```json ```` blocks only on `JSON::ParserError`, validates against `StateGraph::SchemaValidator`, symbolizes keys (`symbolize_keys: true` by default), and converts listed `parser_errors` into retryable `StateGraph::SchemaValidationError` exceptions.

`StateGraph::StructuredNode` separates static cacheable `system_instructions` from dynamic `messages` via `StateGraph::Prompt`, sends the schema to the adapter, and feeds validation or truncation (`:max_tokens` / `:length`) feedback back to the model up to `max_retries`.

- `state_updater` runs **outside** the retry loop so application bugs never trigger another paid LLM call.
- `model:` and `schema:` may be static values or `#call(state)` / `#call(state, context:)` callables for dynamic routing per step.
- Set `cache: true` to mark static `system_instructions` as prefix-cacheable for adapters that support it (such as `Adapters::RubyLLM`).

## Runnable Example: Cyclic Draft / Critic / Revise Workflow

See [`examples/draft_critic.md`](examples/draft_critic.md) ([script](examples/draft_critic.rb)) for the full walkthrough, Mermaid diagram, and standalone script with per-response `Usage` token telemetry, `around_step`, and `observers`. This compact version uses `Adapters::Scripted`'s `String` / `Hash` shorthand so it runs completely offline:

```ruby
require "state_graph"

Draft = Data.define(:subject, :body)
Critique = Data.define(:approved, :feedback)
WorkflowState = Data.define(:topic, :draft, :critique, :revisions, :max_revisions)

draft_schema = StateGraph::Schema.new(
  name: "draft_output",
  json_schema: {
    "type" => "object",
    "required" => %w[subject body],
    "properties" => {
      "subject" => { "type" => "string", "minLength" => 1 },
      "body" => { "type" => "string", "minLength" => 1 }
    },
    "additionalProperties" => false
  },
  parser: ->(data) { Draft.new(subject: data.fetch(:subject), body: data.fetch(:body)) }
)

critique_schema = StateGraph::Schema.new(
  name: "critique_output",
  json_schema: {
    "type" => "object",
    "required" => %w[approved feedback],
    "properties" => {
      "approved" => { "type" => "boolean" },
      "feedback" => { "type" => "string" }
    },
    "additionalProperties" => false
  },
  parser: ->(data) { Critique.new(approved: data.fetch(:approved), feedback: data.fetch(:feedback)) }
)

# 1) invalid JSON (triggers reflection retry) -> 2) draft -> 3) reject -> 4) revised draft -> 5) approve
adapter = StateGraph::Adapters::Scripted.new(
  responses: [
    "not valid json",
    { subject: "Hello", body: "Hi [Name], wanted to follow up." },
    { approved: false, feedback: "Remove the [Name] placeholder." },
    { subject: "Quick follow-up", body: "Wanted to share our latest update." },
    { approved: true, feedback: "Clear and ready to send." }
  ]
)

draft_node = StateGraph::StructuredNode.new(
  adapter: adapter,
  model: "draft-model",
  schema: draft_schema,
  max_retries: 2,
  cache: true,
  prompt_builder: lambda do |state|
    messages = [ StateGraph::Message.user("Write a concise email about: #{state.topic}") ]
    if state.critique && !state.critique.approved
      messages << StateGraph::Message.user("Revise your draft. Feedback: #{state.critique.feedback}")
    end
    StateGraph::Prompt.new(
      system_instructions: [ "You write crisp, placeholder-free emails." ],
      messages: messages
    )
  end,
  state_updater: ->(state, draft, _response) { state.with(draft: draft, revisions: state.revisions + 1) }
)

critic_node = StateGraph::StructuredNode.new(
  adapter: adapter,
  model: "critic-model",
  schema: critique_schema,
  prompt_builder: lambda do |state|
    StateGraph::Prompt.new(
      system_instructions: [ "Approve only drafts free of placeholders." ],
      messages: [ StateGraph::Message.user("Subject: #{state.draft.subject}\nBody: #{state.draft.body}") ]
    )
  end,
  state_updater: ->(state, critique, _response) { state.with(critique: critique) }
)

graph = StateGraph::Graph.new(
  entry: :draft,
  nodes: { draft: draft_node, critique: critic_node },
  edges: {
    draft: :critique,
    critique: {
      target: ->(state) { state.critique.approved || state.revisions >= state.max_revisions ? :approved : :revise },
      targets: { approved: StateGraph::FINISH, revise: :draft }
    }
  },
  max_steps: 10
)

initial_state = WorkflowState.new(topic: "v0.2.0 launch", draft: nil, critique: nil, revisions: 0, max_revisions: 2)
result = StateGraph::Runner.new(graph: graph).call(initial_state)

puts graph.to_mermaid(direction: "TD")
puts "Completed: #{result.completed?}"        # => true
puts "Revisions: #{result.state.revisions}"   # => 2
puts "Final body: #{result.state.draft.body}" # => "Wanted to share our latest update."
```

## Runnable Example: ReAct Tool-Calling Loop & Reasoning Signatures

Use `StateGraph::State`, `StateGraph::Agent`, `StateGraph::Tool`, `StateGraph::ToolNode`, and `StateGraph::ToolsCondition` to build cyclic ReAct agents while preserving provider reasoning signatures (`Claude`, `GPT`, and `Gemini`) across turns. See [`examples/react_agent.md`](examples/react_agent.md) ([script](examples/react_agent.rb)) for the walkthrough, Mermaid diagram, and standalone script with token telemetry, or swap `adapter` to `StateGraph::Adapters::RubyLLM.new` to run live:

```ruby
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
    StateGraph::Message.assistant(
      tool_calls: [ StateGraph::ToolCall.new(id: "call_1", name: "get_weather", arguments: { "city" => "Tokyo" }) ],
      thinking: StateGraph::Thinking.new(
        text: "I should look up Tokyo's current weather.",
        signature: "opaque-provider-signature",
        provider: "anthropic",
        model: "claude-sonnet-4"
      )
    ),
    "It is currently 22°C and sunny in Tokyo."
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

puts result.state.last_message.content # => "It is currently 22°C and sunny in Tokyo."
puts result.thinking.first.provider    # => "anthropic"
puts result.thinking.first.inspect     # signature is automatically [REDACTED]
```

`ToolNode` executes requested calls in provider order, serializes `Hash`/`Array` results to JSON, and returns structured JSON error `:tool` messages instead of crashing when `handle_tool_errors: true` (the default; also accepts `false`, a `StandardError` subclass, or an `Array` of subclasses). `StateGraph::Agent` automatically carries both `tool_calls` and `thinking` into the next turn and records `usage` and `thinking` telemetry.

## Adapters

### `StateGraph::Adapters::RubyLLM` (Optional)

Requires `gem "ruby_llm", "~> 2.0"` in your host application; loaded lazily on first live call. Uses single-turn `chat.generate` so `StateGraph` owns tool execution, retries, and state history. Configure provider credentials via `RubyLLM.configure` (or pass a `RubyLLM::Context` via `context:`) before calling live models.

```ruby
adapter = StateGraph::Adapters::RubyLLM.new(
  provider: :anthropic,          # optional override
  assume_model_exists: false,    # pass true for brand-new/custom model IDs
  fallbacks: %w[gpt-4.1-mini],   # optional fallback model IDs
  drop_unsupported: true,        # default: false; drop unsupported params on fallback providers
  cache_options: nil,            # optional provider-specific cache options
  strict: true                   # strict JSON Schema mode when schema_name is set
)
```

Pass `context:` (a `RubyLLM::Context`) or `chat_factory:` (a `#call(request)` builder) for isolated multi-account configuration or testing.

### `StateGraph::Adapters::Scripted`

Thread-safe in-memory adapter accepting `Response`, `Message`, `ToolCall`, `Array<ToolCall>`, `Hash`, `String`, `Exception`, or `#call(request)` procs. Inspect captured requests with `adapter.requests`.

### Writing a Custom Adapter

See [`examples/custom_adapter.md`](examples/custom_adapter.md) ([script](examples/custom_adapter.rb)) for the walkthrough, Mermaid diagram, and runnable `StdoutAdapter` wired into a `StructuredNode` workflow that logs prompts directly to `$stdout`.

```ruby
class MyCustomAdapter < StateGraph::Adapters::Base
  protected

  def prepare_call(request)
    {
      model: request.model,
      system: request.system_instructions,
      messages: request.messages.map { |m| { role: m.role, content: m.content } },
      schema: request.json_schema
    }
  end

  def perform_call(payload, _request)
    my_http_client.post("/completions", json: payload)
  end

  def normalize_response(raw, request:, duration_ms:)
    StateGraph::Response.new(
      content: raw.fetch("text"),
      model: raw["model"] || request.model,
      usage: StateGraph::Usage.new(
        input_tokens: raw.dig("usage", "input_tokens").to_i,
        output_tokens: raw.dig("usage", "output_tokens").to_i
      ),
      duration_ms: duration_ms,
      raw: raw
    )
  end
end
```

`Adapters::Base` handles monotonic timing and `AdapterError` wrapping automatically. If you prefer a single-method duck type without inheritance, any object implementing `complete(request) -> StateGraph::Response` works identically.

<details>
<summary>Advanced: Optional capability codec subclasses (<code>Thinking</code>, <code>Tools</code>, <code>Usage</code>, <code>Errors</code>)</summary>

Adapters inheriting from `StateGraph::Adapters::Base` can opt into standardized capability codecs by defining nested subclasses of:

- `StateGraph::Adapters::Thinking` — override private `encode_thinking(thinking, target:, request:, context:)` / `decode_thinking(raw_response, request:, tool_calls:)`
- `StateGraph::Adapters::Tools` — override private `encode_tool_definitions(tools, tool_choice:, target:, request:)` / `encode_tool_calls(tool_calls, target:, request:)` / `decode_tool_calls(raw_response, request:)`
- `StateGraph::Adapters::Usage` — override private `decode_usage(raw_response, request:)`
- `StateGraph::Adapters::Errors` — override private `classify_error(error)`

Each base class standardizes initialization (`initialize(adapter:)`) and output coercion while keeping provider logic inside `private` hooks. When omitted, `Base` automatically supplies the base class Null Object (`thinking_adapter`, `tools_adapter`, `usage_adapter`, `errors_adapter`). Subclasses inherit parent codecs and may override any single capability selectively.

</details>

## Checkpointing & Time-Travel History

See [`examples/checkpointing.md`](examples/checkpointing.md) ([script](examples/checkpointing.rb)) for the walkthrough, Mermaid diagram, and standalone example demonstrating mid-flight crash recovery, history inspection, and time-travel forking.

Pass any `StateGraph::Checkpointers::Base` subclass (or 4-method duck type implementing `#save`, `#latest`, `#fetch`, and `#history`) to `Runner.new(graph:, checkpointer:)` to persist immutable, `parent_id`-linked `StateGraph::Checkpoint` snapshots:

```ruby
require "state_graph"

Counter = Data.define(:count)
graph = StateGraph::Graph.new(
  entry: :step_a,
  nodes: {
    step_a: ->(s) { Counter.new(count: s.count + 1) },
    step_b: ->(s) { Counter.new(count: s.count * 10) }
  },
  edges: { step_a: :step_b, step_b: StateGraph::FINISH }
)

checkpointer = StateGraph::Checkpointers::MemorySaver.new # alias: Checkpointers::Memory
runner = StateGraph::Runner.new(graph: graph, checkpointer: checkpointer)

# Run on a durable workflow or conversation thread_id
result = runner.call(Counter.new(count: 1), thread_id: "flow-42")
puts result.state.count             # => 20

# Inspect chronological Checkpoint history (oldest -> newest; accepts optional limit:)
history = runner.history(thread_id: "flow-42", limit: 10)
first_cp = history.first
puts first_cp.finished?             # => false

# Time-travel fork from first_cp (re-runs from first_cp.next_node with optional state override)
forked = runner.call(Counter.new(count: 5), thread_id: "flow-42", checkpoint_id: first_cp.checkpoint_id)
puts forked.state.count             # => 50
```

### PostgreSQL Setup (`StateGraph::Checkpointers::Postgres`)

Backed by `JSONB` + `BIGSERIAL` ordering and transactional two-statement advisory-lock head CAS. `pg` is loaded lazily only when instantiated with `url:`. Host apps own migrations—no runtime DDL is ever executed.

**Rails:**

```bash
bundle add pg
bin/rails generate state_graph:postgres # optional: --table-name custom_checkpoints
bin/rails db:migrate
```

```ruby
checkpointer = StateGraph::Checkpointers::Postgres.new(
  pool: ActiveRecord::Base.connection_pool,
  serializer: StateGraph::Checkpointers::JsonSerializer.new(types: [ Counter ])
)
```

**Standalone Ruby:**

```bash
bundle add pg
# Optional for multi-threaded apps: bundle add connection_pool
```

```ruby
require "pg"
require "state_graph"

# Run once during setup/migrations (never called automatically at runtime)
conn = PG.connect(ENV.fetch("DATABASE_URL"))
conn.exec(StateGraph::Checkpointers::Postgres.schema_sql(table_name: "state_graph_checkpoints"))
conn.close

# Accepts pool:, connection:, or url: (call #close when done with unpooled url: connections)
checkpointer = StateGraph::Checkpointers::Postgres.new(
  url: ENV.fetch("DATABASE_URL"),
  serializer: StateGraph::Checkpointers::JsonSerializer.new(types: [ Counter ])
)
```

### Redis Setup (`StateGraph::Checkpointers::Redis`)

Uses Cluster-safe percent-encoded `{thread_id}` hash tags and atomic Lua scripts. `redis` is loaded lazily only when instantiated with `url:`.

```bash
bundle add redis
# Optional for multi-threaded workers: bundle add connection_pool
```

```ruby
checkpointer = StateGraph::Checkpointers::Redis.new(
  url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0"), # or pool: / client:
  ttl: 86_400,                                             # optional positive Integer seconds (use .to_i on ActiveSupport::Duration)
  key_prefix: "state_graph:checkpoints",
  serializer: StateGraph::Checkpointers::JsonSerializer.new(types: [ Counter ])
)
```

> **Operational note:** Configure Redis with `maxmemory-policy noeviction` for durable checkpoint retention so `:order` and `:items` keys cannot be evicted independently. Call `#close` when finished with unpooled `url:` clients.

### Checkpointing Semantics

- **MemorySaver (`Memory`):** Thread-safe (`Mutex`) in-memory store for tests, local dev, and single-process scripts (not shared across processes/pods).
- **Resume safety:** Omitting `initial_state` on a failed/mid-flight thread resumes from `latest.next_node`; passing `initial_state` without `checkpoint_id:` raises `ConfigurationError`. Interrupted threads require `Runner#resume` (unless forking with both `checkpoint_id:` and `initial_state`). Omitting `initial_state` on a finished thread returns an idempotent `RunResult` (`trace: []`); passing `initial_state` starts a new turn chained to `latest.checkpoint_id`.
- **Optimistic concurrency:** Linear writes enforce atomic head compare-and-swap (enabled when `#save` / `#write_checkpoint` accepts `expected_parent_id:`) and raise `CheckpointConflictError` on concurrent advances.
- **OO JSON serialization:** `State`, `Prompt`, `Message`, `ToolCall`, `Thinking`, and `Usage` implement ActiveSupport-compatible `#as_json` / `#to_json` / `.from_h`. `Checkpointers::JsonSerializer` uses an explicit allowlist (zero `Marshal.load` or dynamic `const_get`); register custom `Data.define` or `#as_json`/`.from_h` classes via `types: [ YourState ]`.

## Human-in-the-Loop Interrupts & Resume

See [`examples/human_in_the_loop.md`](examples/human_in_the_loop.md) ([script](examples/human_in_the_loop.rb)) for the walkthrough, Mermaid diagram, and standalone refund-approval workflow with conditional routing.

Call `StateGraph.interrupt(payload)` inside any node (or inside a `ToolNode` tool) to pause execution before a side effect runs. With a checkpointer and `thread_id:`, `Runner` persists an interrupted checkpoint, emits `TraceStep(status: :interrupted)`, and returns a `RunResult` with `interrupted? == true`, `interrupt_payload`, and `checkpoint_id`:

```ruby
require "state_graph"

ReviewState = Data.define(:topic, :draft, :approved)

draft_node = ->(state) { state.with(draft: "Launch update for #{state.topic}") }

human_review = lambda do |state, context:|
  StateGraph.interrupt(draft: state.draft) unless context.resumed?

  case context.resume_value
  in { action: :approve }
    state.with(approved: true)
  in { action: :edit, draft: revised }
    state.with(draft: revised, approved: true)
  in { action: :cancel }
    state.with(approved: false)
  end
end

publish_node = ->(state) { state }

graph = StateGraph::Graph.new(
  entry: :draft,
  nodes: { draft: draft_node, human_review: human_review, publish: publish_node },
  edges: {
    draft: :human_review,
    human_review: ->(state) { state.approved ? :publish : StateGraph::FINISH },
    publish: StateGraph::FINISH
  }
)

checkpointer = StateGraph::Checkpointers::MemorySaver.new
runner = StateGraph::Runner.new(graph: graph, checkpointer: checkpointer)

paused = runner.call(ReviewState.new(topic: "v0.2.0", draft: nil, approved: false), thread_id: "post-1")
puts paused.interrupted?       # => true
puts paused.interrupt_payload  # => { draft: "Launch update for v0.2.0" }

resumed = runner.resume(
  thread_id: "post-1",
  checkpoint_id: paused.checkpoint_id,
  input: { action: :edit, draft: "Revised launch update for v0.2.0" }
)
puts resumed.completed?        # => true
puts resumed.state.draft       # => "Revised launch update for v0.2.0"
puts resumed.state.approved    # => true
```

- **Replay semantics:** `Runner#resume` replays the interrupted node from the top rather than holding an in-memory Fiber. Place paid LLM calls or external mutations in a preceding node or after the `unless context.resumed?` guard.
- **Multi-tool batches:** `Tool` blocks accept `(args, context:)` and `ToolNode` never catches `InterruptSignal` (even with `handle_tool_errors: true`). Completed tool results are cached across the pause, `context.resumed?` is `true` only for the interrupting `tool_call.id`, and `context` resets before subsequent calls.
- **Falsy inputs & isolation:** Check `context.resumed?` (not truthiness of `context.resume_value`) so resuming with `false` or `nil` never re-interrupts. `context.interrupt_payload` holds the original frozen payload, and resume fields reset before downstream nodes run.
- **Stale-resume protection:** Passing `checkpoint_id:` to `Runner#resume(thread_id:, input: nil, checkpoint_id: nil, metadata: {}, raise_on_error: true)` rejects stale heads with `CheckpointConflictError` (`CheckpointNotFoundError` if missing). On retries after a downstream failure, dispatch `latest.interrupted? ? runner.resume(...) : runner.call(thread_id:)`.
- **Control-flow signal:** `StateGraph::InterruptSignal` inherits directly from `StandardError` (not `StateGraph::Error`) so `rescue StateGraph::Error` never swallows pauses. Custom error-reporting hooks should `raise if e.is_a?(StateGraph::InterruptSignal)`. Calling `StateGraph.interrupt` inside an edge router raises `RoutingError`.

## Streaming & Parallel Fan-Out

See [`examples/parallel_fan_out.md`](examples/parallel_fan_out.md) ([script](examples/parallel_fan_out.rb)) for the walkthrough, Mermaid diagram, and standalone example combining dynamic `Send` fan-out, static parallel edges, `Reducer::APPEND`, `on_conflict:`, and streaming.

### Streaming Events (`Runner#stream`)

Call `Runner#stream` (or `Runner#stream_resume`) without a block to receive a lazy Ruby `Enumerator` of immutable `StateGraph::StreamEvent` records (`:token`, `:step_update`, `:fan_in`, `:interrupt`, `:error`, `:run_complete`), or pass a block to stream inline and receive the final `RunResult`:

```ruby
require "state_graph"

draft = lambda do |state, context:|
  context.emit_token("Hello ")
  context.emit_token(state[:name])
  state.merge(greeting: "Hello #{state[:name]}")
end

graph = StateGraph::Graph.new(entry: :draft, nodes: { draft: draft })
runner = StateGraph::Runner.new(graph: graph)

# Lazy Enumerator (steps execute only as consumed)
tokens = runner.stream({ name: "Ruby" }).select(&:token?).map(&:chunk)
# => ["Hello ", "Ruby"]

# Block form executes inline and returns RunResult
result = runner.stream({ name: "Ruby" }) { |event| puts "#{event.type}: #{event.node_name}" }
puts result.state[:greeting] # => "Hello Ruby"
```

### Map-Reduce Fan-Out (`Send` & `Reducer`)

Conditional routers may return a `StateGraph::Send` or an `Array` of `Send` / node keys, and static edges accept an `Array` of target nodes (e.g., `split: [ :a, :b ]`). Configure per-field reducers via `Graph.new(..., reducers:)` (or a whole-state `#call(base_state, branch_outputs)` callable). Built-in field reducers are `Reducer::REPLACE`, `Reducer::APPEND`, and `Reducer::MERGE`.

```ruby
require "state_graph"

split = ->(state) { state }
worker = ->(state) { { results: [ state[:item].upcase ] } }
join = ->(state) { state }

graph = StateGraph::Graph.new(
  entry: :split,
  nodes: { split: split, worker: worker, join: join },
  edges: {
    split: ->(state) { state[:items].map { |item| StateGraph::Send.new(:worker, { item: item }) } },
    worker: :join,
    join: StateGraph::FINISH
  },
  reducers: { results: StateGraph::Reducer::APPEND }
)

runner = StateGraph::Runner.new(graph: graph, max_concurrency: 4)
result = runner.call({ items: %w[a b c], results: [] })
puts result.state[:results].inspect # => ["A", "B", "C"]
```

When two or more parallel branches modify the same field without a configured reducer, `Reducer` invokes `on_conflict:` on the caller thread with an immutable `Reducer::Conflict` (`key`, `base_value`, dispatch-ordered `writes`, `step_number`). The default is `Reducer::RAISE` (matching LangGraph's one-write-per-step `InvalidUpdateError`); built-ins `Reducer::LAST_WRITE_WINS` and `Reducer::FIRST_WRITE_WINS` or any `#call(conflict)` are also supported:

```ruby
prefer_planner = lambda do |conflict|
  winner = conflict.writes.find { |write| write.node_name == :planner } || conflict.writes.last
  winner.value
end

reducer = StateGraph::Reducer.new(
  { results: StateGraph::Reducer::APPEND },
  on_conflict: prefer_planner
)
```

- **Threading & GVL:** Ruby threads release the GVL during I/O waits (HTTP LLM calls, DB reads, `sleep`). `max_concurrency:` (default `4`, `1` for inline sequential execution) caps in-flight work regardless of CPU core count.
- **Deterministic fan-in:** Worker threads never yield to caller Fibers or call observers directly; events are drained on the caller thread and reduced in dispatch order. `around_step` hooks run inside worker threads when `max_concurrency > 1` and must be thread-safe.
- **Reducer deltas:** `Reducer::APPEND` receives only newly appended elements (unchanged input prefix stripped); `REPLACE` and custom reducers receive the branch's full written value.
- **Early cancellation:** Prefer block form, `#each`, or `#take` for early exit; abandoning a manual `enum.next` enumerator mid-fan-out lets queued branches finish.
- **Checkpoints & interrupts:** Fan-out frontiers persist in checkpoint metadata (`Checkpoint#pending_targets`) with zero DB/Redis schema changes; a crash mid-superstep re-runs that superstep on resume. `StateGraph.interrupt` is not supported inside parallel fan-out branches (interrupt before fan-out or after fan-in).

## Hooks, Observers & Error Telemetry

`StateGraph::Runner` accepts optional `around_step:` callables (`#call(context, state, &step)`) that wrap node execution in onion order—compatible with tracing helpers such as OpenTelemetry's `tracer.in_span`—while keeping post-step `observers` isolated via `on_observer_error`. Each `TraceStep` carries `status` of `:completed`, `:interrupted`, or `:failed`:

```ruby
span_hook = ->(context, _state, &step) { tracer.in_span("state_graph.#{context.node_name}", &step) }
runner = StateGraph::Runner.new(graph: graph, around_step: span_hook, observers: telemetry_observer)
result = runner.call(initial_state)

result.trace.first.started_at  # => UTC Time
result.trace.first.finished_at # => UTC Time
result.trace.first.duration_ms # => monotonic Integer ms
```

### Error Hierarchy

All runtime errors inherit from `StateGraph::Error`:

| Error Class | When Raised | Key Telemetry |
| :--- | :--- | :--- |
| `ConfigurationError` | Invalid graph, node, edge, schema, or hook configuration | — |
| `UnknownToolError` | Tool call references an unregistered tool name | `tool_name`, `tool_call_id` |
| `SchemaValidationError` | Response fails JSON parsing or JSON Schema validation | `raw_payload`, `validation_error` |
| `ValidationExhaustedError` | `StructuredNode` exhausts `max_retries` | `attempts`, `last_error`, `usage`, `model`, `provider`, `finish_reason`, `raw_content`, `duration_ms` |
| `AdapterError` | Provider transport or adapter failure | `cause_error`, `retryable?`, `status_code`, `usage`, `attempts` |
| `NodeExecutionError` | Node raises during execution (original exception on `#cause`) | `node_name`, `step_number`, `state`, `trace`, `total_usage`, `total_duration_ms`, `thinking` |
| `RoutingError` | Outgoing edge raises after node completes (original on `#cause`) | `node_name`, `step_number`, `state` (post-node), `trace`, `total_usage`, `total_duration_ms`, `thinking` |
| `ReducerError` | Parallel fan-in reduction or `on_conflict` conflict/error (original on `#cause`) | `step_number`, `state`, `trace`, `conflict`, `total_usage`, `total_duration_ms`, `thinking` |
| `MaxStepsExceededError` | Execution exceeds `Graph#max_steps` | `max_steps`, `trace`, `total_usage`, `total_duration_ms`, `thinking` |
| `CheckpointError` | Checkpointer persistence, lookup, serialization, invalid resume state, or topology mismatch | `thread_id`, `checkpoint_id`, `state`, `trace`, `cause_error`, `total_usage`, `total_duration_ms`, `thinking` |
| `CheckpointNotFoundError` | Requested `checkpoint_id` does not exist for `thread_id` | Inherits `CheckpointError` |
| `CheckpointConflictError` | Thread head checkpoint already advanced during linear save or stale `Runner#resume` | Inherits `CheckpointError` |

Pass `raise_on_error: false` to `Runner#call` or `Runner#resume` to receive a failed `StateGraph::RunResult` (`result.failed? == true`, `result.error`, `result.state`, `result.trace`, `result.total_usage`) instead of raising runtime execution or checkpoint errors (`ConfigurationError` always raises eagerly). Note that `StateGraph::InterruptSignal` inherits directly from `StandardError` (not `StateGraph::Error`) because it is an internal HITL control-flow signal (`#payload`), not a failure.

## RBS / Steep Type Checking

The gem ships full RBS signatures under `sig/`. Configure your `Steepfile` to load them via `rbs collection` / installed gem signatures (or use `signature "path/to/state_graph/sig"` for local checkouts):

```ruby
target :app do
  library "state_graph"
  check "lib"
end
```

## Development

```bash
bundle install
bundle exec rake   # runs rspec, steep check, and rubocop
```

Run individual tasks with `bundle exec rspec`, `bundle exec steep check`, `bundle exec rubocop`, or `gem build state_graph.gemspec --strict`.

### Releasing

Releases are published to RubyGems.org via GitHub Actions **Trusted Publishing** (`.github/workflows/release.yml`, zero stored API keys).

1. **One-time RubyGems setup:** On RubyGems.org, open `state_graph` → **Trusted Publishers** → add a GitHub Actions publisher with:
   - **Repository owner:** `JakeKaad`
   - **Repository name:** `state_graph`
   - **Workflow filename:** `release.yml`
   - **Environment:** `release`
2. **Prepare & trigger a release:** Preview the bump and `CHANGELOG.md` notes, then run the release script from a clean `main` branch:

   ```bash
   ruby script/release.rb minor --dry-run   # preview 0.x.y -> 0.(x+1).0
   ruby script/release.rb 0.3.0             # bump, verify, commit, tag v0.3.0, and push
   ```

   Pushing the `v*` tag triggers `.github/workflows/release.yml`, which runs `rspec`, `steep`, `rubocop`, and `gem build --strict` on Ruby `3.3`, `3.4`, and `4.0`, publishes the gem to RubyGems.org, and creates the GitHub Release from `CHANGELOG.md`.

## License

Released under the [MIT License](LICENSE).
