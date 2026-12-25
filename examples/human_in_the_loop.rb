# Walkthrough & Mermaid diagram: examples/human_in_the_loop.md
# Run: bundle exec ruby examples/human_in_the_loop.rb

require "state_graph"

RefundState = Data.define(:ticket_id, :amount_cents, :reason, :status, :note)

triage = ->(state) { state.with(status: :pending_approval) }

manager_approval = lambda do |state, context:|
  unless context.resumed?
    StateGraph.interrupt(
      ticket_id: state.ticket_id,
      amount_cents: state.amount_cents,
      reason: state.reason
    )
  end

  case context.resume_value
  in { decision: :approve, note: }
    state.with(status: :approved, note: note)
  in { decision: :adjust, amount_cents:, note: }
    state.with(status: :approved, amount_cents: amount_cents, note: note)
  in { decision: :reject, note: }
    state.with(status: :rejected, note: note)
  end
end

issue_refund = ->(state) { state.with(status: :refunded) }
notify_rejection = ->(state) { state.with(status: :closed_rejected) }

graph = StateGraph::Graph.new(
  entry: :triage,
  nodes: {
    triage: triage,
    manager_approval: manager_approval,
    issue_refund: issue_refund,
    notify_rejection: notify_rejection
  },
  edges: {
    triage: :manager_approval,
    manager_approval: {
      target: ->(state) { state.status == :approved ? :approved : :rejected },
      targets: { approved: :issue_refund, rejected: :notify_rejection }
    },
    issue_refund: StateGraph::FINISH,
    notify_rejection: StateGraph::FINISH
  }
)

checkpointer = StateGraph::Checkpointers::MemorySaver.new
runner = StateGraph::Runner.new(graph: graph, checkpointer: checkpointer)

puts graph.to_mermaid(direction: "TD")

initial_state = RefundState.new(
  ticket_id: "TCK-42",
  amount_cents: 8_900,
  reason: "Damaged package",
  status: :new,
  note: nil
)

paused = runner.call(initial_state, thread_id: "refund-42")
puts "Paused: #{paused.interrupted?}"
puts "Interrupt payload: #{paused.interrupt_payload.inspect}"

resumed = runner.resume(
  thread_id: "refund-42",
  checkpoint_id: paused.checkpoint_id,
  input: { decision: :adjust, amount_cents: 4_500, note: "Partial credit approved" }
)
puts "Completed: #{resumed.completed?}"
puts "Final status: #{resumed.state.status}"
puts "Final amount: #{resumed.state.amount_cents}"
