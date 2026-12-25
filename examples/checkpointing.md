# Durable Checkpointing, Crash Recovery & Time-Travel

Demonstrates mid-flight crash recovery without re-running completed nodes, chronological `Runner#history` inspection, and time-travel forking from an earlier checkpoint using `Checkpointers::MemorySaver` (swappable for `Checkpointers::Postgres` or `Checkpointers::Redis`).

**Runnable script:** [`checkpointing.rb`](checkpointing.rb) · **Run:** `bundle exec ruby examples/checkpointing.rb`

## Graph Topology

```mermaid
flowchart TD
  __start__(["START"])
  validate_order["validate_order"]
  calculate_tax["calculate_tax"]
  issue_receipt["issue_receipt"]
  __finish__(["FINISH"])
  __start__ --> validate_order
  validate_order --> calculate_tax
  calculate_tax --> issue_receipt
  issue_receipt --> __finish__
```

## How It Works

1. **Linear durable pipeline:** `OrderState` moves through `validate_order` → `calculate_tax` → `issue_receipt` with `Checkpointers::MemorySaver` persisting a snapshot after every completed step on `thread_id: "order-101"`.
2. **Mid-flight crash (`Attempt 1`):** `validate_order` completes and saves a checkpoint with `next_node: :calculate_tax`. `calculate_tax` raises `"Tax service timeout"` on its first run; `raise_on_error: false` captures the failed `RunResult`.
3. **Zero-duplicate-work recovery:** Calling `runner.call(thread_id: "order-101")` without `initial_state` resumes directly from `:calculate_tax`, producing `$108.00` while `validation_runs` stays `1`.
4. **History & time-travel fork:** `runner.history(thread_id: "order-101")` returns chronological checkpoints. Passing `checkpoint_id: first_cp.checkpoint_id` with modified state (`subtotal_cents: 5_000`) forks execution from `first_cp.next_node` (`:calculate_tax`), producing `$54.00`.

## Expected Output

*(Printed after the Mermaid diagram above.)*

```text
Attempt 1 failed: true
Recovered receipt: Order ORD-101: $108.00
Validation runs before fork: 1
History count: 3
Forked receipt: Order ORD-101: $54.00
```
