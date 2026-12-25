# Cyclic Draft / Critic / Revise Workflow

Demonstrates `StateGraph::StructuredNode` schema-validation reflection retries, a bounded critic-driven revision cycle, `around_step` / `observers` hooks, and aggregated `Usage` token telemetry running completely offline via `Adapters::Scripted`.

**Runnable script:** [`draft_critic.rb`](draft_critic.rb) · **Run:** `bundle exec ruby examples/draft_critic.rb`

## Graph Topology

```mermaid
flowchart TD
  __start__(["START"])
  draft["draft"]
  critique["critique"]
  __finish__(["FINISH"])
  __start__ --> draft
  draft --> critique
  critique -.->|"approved"| __finish__
  critique -.->|"revise"| draft
```

## How It Works

1. **Typed state & schemas:** Defines immutable `WorkflowState` (`topic`, `draft`, `critique`, `revisions`, `max_revisions`) plus `Draft` and `Critique` value objects validated by `StateGraph::Schema`.
2. **Turn 1 (`draft` reflection retry):** `Adapters::Scripted` first returns `"not valid json"`. `StructuredNode` catches the `SchemaValidationError` and automatically retries with validation feedback (`max_retries: 2`), succeeding on the second response (`"Hi [Name], wanted to follow up."`).
3. **Turn 2 (`critique` → `:revise`):** `critic_node` rejects the `[Name]` placeholder (`approved: false`), and the conditional `targets:` map routes `:revise` back to `:draft`.
4. **Turns 3–4 (`draft` → `critique` → `:approved`):** `draft_node` appends the critic's feedback to its prompt, removes the placeholder, and `critic_node` approves. Execution terminates with aggregated `Usage` across all 5 model calls (including the retry) alongside `around_step` and `observers` trace steps.

## Expected Output

*(Printed after the Mermaid diagram above.)*

```text
Completed: true
Revisions: 2
Final body: Wanted to share our latest update.
Total tokens: 414
Trace: 1:draft->critique, 2:critique->draft, 3:draft->critique, 4:critique->__finish__
```
