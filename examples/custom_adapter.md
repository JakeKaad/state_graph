# Custom Adapter Logging to STDOUT

Demonstrates subclassing `StateGraph::Adapters::Base` with the three `protected` hooks (`prepare_call`, `perform_call`, `normalize_response`) to build a minimal adapter that logs prompts to `$stdout` and plugs directly into `StateGraph::StructuredNode`.

**Runnable script:** [`custom_adapter.rb`](custom_adapter.rb) · **Run:** `bundle exec ruby examples/custom_adapter.rb`

## Graph Topology

```mermaid
flowchart TD
  __start__(["START"])
  summarize["summarize"]
  format_post["format_post"]
  __finish__(["FINISH"])
  __start__ --> summarize
  summarize --> format_post
  format_post --> __finish__
```

## How It Works

1. **Three-hook adapter contract:** `StdoutAdapter < StateGraph::Adapters::Base` inherits monotonic `duration_ms` timing and `StateGraph::AdapterError` wrapping while implementing:
   - `prepare_call(request)` — shapes `StateGraph::Request` into a plain `Hash` payload.
   - `perform_call(payload, request)` — logs `[StdoutAdapter] model=... schema=... prompt=...` to `$stdout` (or an injected `io:`) and runs an optional `&responder` block.
   - `normalize_response(raw, request:, duration_ms:)` — returns a `StateGraph::Response` with `StateGraph::Usage`.
2. **Drop-in `StructuredNode` integration:** `:summarize` validates the adapter's JSON response against the `release_headline` schema, passes the parsed headline to `:format_post`, and finishes with aggregated token usage (`37` tokens).

## Expected Output

*(The `[StdoutAdapter]` line prints when `:summarize` runs, before the Mermaid diagram; the summary lines print after it.)*

```text
[StdoutAdapter] model=stdout-demo schema=release_headline prompt="Added Postgres/Redis checkpointers, HITL interrupts, and streaming."
Formatted: ANNOUNCEMENT: StateGraph v0.2 adds durable checkpoints and streaming
Total tokens: 37
```
