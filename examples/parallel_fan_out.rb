# Walkthrough & Mermaid diagram: examples/parallel_fan_out.md
# Run: bundle exec ruby examples/parallel_fan_out.rb

require "state_graph"

BriefState = Data.define(:topics, :findings, :checks, :verdict, :summary)

plan = ->(state) { state }

research_worker = lambda do |payload, context:|
  topic = payload.fetch(:topic)
  context.emit_token("[#{topic}] ")
  { findings: [ "#{topic}: verified" ] }
end

tone_check = ->(state) { state.with(checks: state.checks + [ "tone:clear" ], verdict: :pass) }
fact_check = ->(state) { state.with(checks: state.checks + [ "facts:cited" ], verdict: :needs_citations) }

synthesize = lambda do |state, context:|
  summary = "#{state.findings.size} topics (#{state.verdict})"
  context.emit_token(summary)
  state.with(summary: summary)
end

reducer = StateGraph::Reducer.new(
  {
    findings: StateGraph::Reducer::APPEND,
    checks: StateGraph::Reducer::APPEND
  },
  on_conflict: lambda do |conflict|
    conflict.writes.any? { |write| write.value == :needs_citations } ? :needs_citations : :pass
  end
)

graph = StateGraph::Graph.new(
  entry: :plan,
  nodes: {
    plan: plan,
    research_worker: research_worker,
    tone_check: tone_check,
    fact_check: fact_check,
    synthesize: synthesize
  },
  edges: {
    plan: {
      target: ->(state) { state.topics.map { |topic| StateGraph::Send.new(:research_worker, { topic: topic }) } },
      targets: [ :research_worker ]
    },
    research_worker: [ :tone_check, :fact_check ],
    tone_check: :synthesize,
    fact_check: :synthesize,
    synthesize: StateGraph::FINISH
  },
  reducers: reducer
)

runner = StateGraph::Runner.new(graph: graph, max_concurrency: 3)

tokens = []
fan_in_stages = 0

initial_state = BriefState.new(topics: %w[pricing roadmap security], findings: [], checks: [], verdict: nil, summary: nil)
result = runner.stream(initial_state) do |event|
  case event.type
  when :token
    tokens << event.chunk
  when :fan_in
    fan_in_stages += 1
  end
end

puts graph.to_mermaid(direction: "TD")
puts "Findings: #{result.state.findings.join(', ')}"
puts "Checks: #{result.state.checks.join(', ')}"
puts "Verdict: #{result.state.verdict}"
puts "Summary: #{result.state.summary}"
puts "Streamed tokens: #{tokens.size}"
puts "Fan-in stages: #{fan_in_stages}"
