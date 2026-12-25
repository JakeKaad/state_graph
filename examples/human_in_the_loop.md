# Human-in-the-Loop Interrupts & Resume

Demonstrates pausing a conditional approval workflow with `StateGraph.interrupt`, inspecting the frozen payload on the interrupted `RunResult`, and resuming execution with `Runner#resume` using Ruby pattern matching on `context.resume_value`.

**Runnable script:** [`human_in_the_loop.rb`](human_in_the_loop.rb) · **Run:** `bundle exec ruby examples/human_in_the_loop.rb`

## Graph Topology

```mermaid
flowchart TD
  __start__(["START"])
  triage["triage"]
  manager_approval["manager_approval"]
  issue_refund["issue_refund"]
  notify_rejection["notify_rejection"]
  __finish__(["FINISH"])
  __start__ --> triage
  triage --> manager_approval
  manager_approval -.->|"approved"| issue_refund
  manager_approval -.->|"rejected"| notify_rejection
  issue_refund --> __finish__
  notify_rejection --> __finish__
```

## How It Works

1. **Initial triage:** `triage` marks `RefundState` as `:pending_approval` and routes to `manager_approval`.
2. **Pause before side effects:** Inside `manager_approval`, `StateGraph.interrupt(...)` fires because `context.resumed?` is `false`. `Runner` persists an interrupted checkpoint on `thread_id: "refund-42"` and returns `paused` (`paused.interrupted? == true`) with the frozen `interrupt_payload`—without holding an open Ruby Fiber or process.
3. **Durable resume & pattern matching:** `runner.resume(thread_id: "refund-42", checkpoint_id: paused.checkpoint_id, input: { decision: :adjust, amount_cents: 4_500, ... })` verifies `checkpoint_id` has not gone stale, replays `manager_approval` with `context.resumed? == true`, matches `{ decision: :adjust, ... }` via `case ... in`, and routes `:approved` → `:issue_refund` → `StateGraph::FINISH`.

## Expected Output

*(Printed after the Mermaid diagram above.)*

```text
Paused: true
Interrupt payload: {ticket_id: "TCK-42", amount_cents: 8900, reason: "Damaged package"}
Completed: true
Final status: refunded
Final amount: 4500
```
