# Walkthrough & Mermaid diagram: examples/custom_adapter.md
# Run: bundle exec ruby examples/custom_adapter.rb

require "json"
require "state_graph"

# Minimal custom adapter that logs each request to STDOUT (or any IO) and returns a deterministic response.
class StdoutAdapter < StateGraph::Adapters::Base
  def initialize(io: $stdout, &responder)
    @io = io
    @responder = responder
  end

  protected

  def prepare_call(request)
    {
      model: request.model,
      system: request.system_instructions,
      messages: request.messages.map { |message| { role: message.role, content: message.content } },
      schema_name: request.schema_name
    }
  end

  def perform_call(payload, request)
    prompt = payload.fetch(:messages).last&.fetch(:content)
    io.puts("[StdoutAdapter] model=#{payload[:model]} schema=#{payload[:schema_name] || 'text'} prompt=#{prompt.inspect}")
    text = responder ? responder.call(request) : "Echo: #{prompt}"
    { "text" => text, "input_tokens" => 25, "output_tokens" => 12 }
  end

  def normalize_response(raw, request:, duration_ms:)
    StateGraph::Response.new(
      content: raw.fetch("text"),
      model: request.model,
      usage: StateGraph::Usage.new(
        input_tokens: raw.fetch("input_tokens"),
        output_tokens: raw.fetch("output_tokens")
      ),
      duration_ms: duration_ms,
      raw: raw
    )
  end

  private

  attr_reader :io, :responder
end

ReleaseState = Data.define(:notes, :headline, :formatted)

headline_schema = StateGraph::Schema.new(
  name: "release_headline",
  json_schema: {
    "type" => "object",
    "required" => %w[headline],
    "properties" => { "headline" => { "type" => "string", "minLength" => 1 } },
    "additionalProperties" => false
  },
  parser: ->(data) { data.fetch(:headline) }
)

adapter = StdoutAdapter.new do |_request|
  JSON.generate(headline: "StateGraph v0.2 adds durable checkpoints and streaming")
end

summarize = StateGraph::StructuredNode.new(
  adapter: adapter,
  model: "stdout-demo",
  schema: headline_schema,
  prompt_builder: lambda do |state|
    StateGraph::Prompt.new(
      system_instructions: [ "Write a single-line release headline." ],
      messages: [ StateGraph::Message.user(state.notes) ]
    )
  end,
  state_updater: ->(state, headline, _response) { state.with(headline: headline) }
)

format_post = ->(state) { state.with(formatted: "ANNOUNCEMENT: #{state.headline}") }

graph = StateGraph::Graph.new(
  entry: :summarize,
  nodes: { summarize: summarize, format_post: format_post },
  edges: { summarize: :format_post, format_post: StateGraph::FINISH }
)

initial_state = ReleaseState.new(notes: "Added Postgres/Redis checkpointers, HITL interrupts, and streaming.", headline: nil, formatted: nil)
result = StateGraph::Runner.new(graph: graph).call(initial_state)

puts graph.to_mermaid(direction: "TD")
puts "Formatted: #{result.state.formatted}"
puts "Total tokens: #{result.total_usage.total_tokens}"
