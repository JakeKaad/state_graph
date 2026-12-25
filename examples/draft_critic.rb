# Walkthrough & Mermaid diagram: examples/draft_critic.md
# Run: bundle exec ruby examples/draft_critic.rb

require "json"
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

# Offline scripted adapter:
# 1) invalid JSON (triggers StructuredNode reflection retry)
# 2) initial draft containing a placeholder
# 3) critic rejects the draft
# 4) revised draft removes the placeholder
# 5) critic approves the revised draft
adapter = StateGraph::Adapters::Scripted.new(
  responses: [
    StateGraph::Response.new(
      content: "not valid json",
      model: "draft-model",
      usage: StateGraph::Usage.new(input_tokens: 40, output_tokens: 10)
    ),
    StateGraph::Response.new(
      content: JSON.generate(subject: "Hello", body: "Hi [Name], wanted to follow up."),
      model: "draft-model",
      usage: StateGraph::Usage.new(input_tokens: 80, output_tokens: 20)
    ),
    StateGraph::Response.new(
      content: JSON.generate(approved: false, feedback: "Remove the [Name] placeholder."),
      model: "critic-model",
      usage: StateGraph::Usage.new(input_tokens: 60, output_tokens: 15)
    ),
    StateGraph::Response.new(
      content: JSON.generate(subject: "Quick follow-up", body: "Wanted to share our latest update."),
      model: "draft-model",
      usage: StateGraph::Usage.new(input_tokens: 90, output_tokens: 22)
    ),
    StateGraph::Response.new(
      content: JSON.generate(approved: true, feedback: "Clear and ready to send."),
      model: "critic-model",
      usage: StateGraph::Usage.new(input_tokens: 65, output_tokens: 12)
    )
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

trace_log = []
span_hook = ->(_context, _state, &step) { step.call }
observer = ->(trace_step) { trace_log << "#{trace_step.step_number}:#{trace_step.node_name}->#{trace_step.next_node}" }

initial_state = WorkflowState.new(topic: "v0.2.0 launch", draft: nil, critique: nil, revisions: 0, max_revisions: 2)
result = StateGraph::Runner.new(graph: graph, around_step: span_hook, observers: observer).call(initial_state)

puts graph.to_mermaid(direction: "TD")
puts "Completed: #{result.completed?}"
puts "Revisions: #{result.state.revisions}"
puts "Final body: #{result.state.draft.body}"
puts "Total tokens: #{result.total_usage.total_tokens}"
puts "Trace: #{trace_log.join(', ')}"
