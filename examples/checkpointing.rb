# Walkthrough & Mermaid diagram: examples/checkpointing.md
# Run: bundle exec ruby examples/checkpointing.rb

require "state_graph"

OrderState = Data.define(:order_id, :subtotal_cents, :tax_cents, :total_cents, :receipt)

validation_runs = 0
tax_attempts = 0

validate_order = lambda do |state|
  validation_runs += 1
  state.with(tax_cents: 0, total_cents: state.subtotal_cents)
end

calculate_tax = lambda do |state|
  tax_attempts += 1
  raise "Tax service timeout" if tax_attempts == 1

  tax = (state.subtotal_cents * 0.08).round
  state.with(tax_cents: tax, total_cents: state.subtotal_cents + tax)
end

issue_receipt = lambda do |state|
  state.with(receipt: format("Order %s: $%.2f", state.order_id, state.total_cents / 100.0))
end

graph = StateGraph::Graph.new(
  entry: :validate_order,
  nodes: {
    validate_order: validate_order,
    calculate_tax: calculate_tax,
    issue_receipt: issue_receipt
  },
  edges: {
    validate_order: :calculate_tax,
    calculate_tax: :issue_receipt,
    issue_receipt: StateGraph::FINISH
  }
)

checkpointer = StateGraph::Checkpointers::MemorySaver.new
runner = StateGraph::Runner.new(graph: graph, checkpointer: checkpointer)

puts graph.to_mermaid(direction: "TD")

initial_state = OrderState.new(order_id: "ORD-101", subtotal_cents: 10_000, tax_cents: 0, total_cents: 0, receipt: nil)
failed = runner.call(initial_state, thread_id: "order-101", raise_on_error: false)
puts "Attempt 1 failed: #{failed.failed?}"

# Resume from the last saved checkpoint without re-running validate_order.
recovered = runner.call(thread_id: "order-101")
puts "Recovered receipt: #{recovered.state.receipt}"
puts "Validation runs before fork: #{validation_runs}"

history = runner.history(thread_id: "order-101")
first_cp = history.first
forked = runner.call(
  first_cp.state.with(subtotal_cents: 5_000),
  thread_id: "order-101",
  checkpoint_id: first_cp.checkpoint_id
)
puts "History count: #{history.size}"
puts "Forked receipt: #{forked.state.receipt}"
