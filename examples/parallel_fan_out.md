# Parallel Fan-Out, Streaming & Conflict Resolution

Demonstrates dynamic `StateGraph::Send` map-reduce fan-out, static parallel `Array` edges, `Reducer::APPEND`, a custom `on_conflict:` policy for concurrent writes, and lazy token/fan-in streaming via `Runner#stream`.

**Runnable script:** [`parallel_fan_out.rb`](parallel_fan_out.rb) · **Run:** `bundle exec ruby examples/parallel_fan_out.rb`

## Graph Topology

```mermaid
flowchart TD
  __start__(["START"])
  plan["plan"]
  research_worker["research_worker"]
  tone_check["tone_check"]
  fact_check["fact_check"]
  synthesize["synthesize"]
  __finish__(["FINISH"])
  __start__ --> plan
  plan -.->|"conditional"| research_worker
  research_worker --> tone_check
  research_worker --> fact_check
  tone_check --> synthesize
  fact_check --> synthesize
  synthesize --> __finish__
```

## How It Works

1. **Superstep 1 — Dynamic map-reduce (`StateGraph::Send`):** `plan`'s conditional router maps each topic (`pricing`, `roadmap`, `security`) to `StateGraph::Send.new(:research_worker, { topic: topic })` (`targets: [ :research_worker ]`). Up to `max_concurrency: 3` threads run `research_worker`, streaming tokens via `context.emit_token`, while `Reducer::APPEND` merges `:findings` in deterministic dispatch order.
2. **Superstep 2 — Static parallel fan-out & `on_conflict:`:** `research_worker: [ :tone_check, :fact_check ]` dispatches two parallel audit branches. Both append to `:checks` (`Reducer::APPEND`) and concurrently write `:verdict` (`:pass` vs `:needs_citations`), invoking the custom `on_conflict:` rule on the caller thread so `:needs_citations` wins deterministically.
3. **Convergence & streaming (`Runner#stream`):** Both audit branches converge into `:synthesize`, emitting `:token` and `:fan_in` (`2` fan-in stages) `StreamEvent`s on the caller thread.

## Expected Output

*(Printed after the Mermaid diagram above.)*

```text
Findings: pricing: verified, roadmap: verified, security: verified
Checks: tone:clear, facts:cited
Verdict: needs_citations
Summary: 3 topics (needs_citations)
Streamed tokens: 4
Fan-in stages: 2
```
