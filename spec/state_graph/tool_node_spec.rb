require "spec_helper"

RSpec.describe StateGraph::ToolNode do
  def state_with(*calls)
    StateGraph::State.new(messages: [ StateGraph::Message.assistant("", tool_calls: calls) ])
  end

  it "executes tool calls in order for Array[Tool] and serializes results to JSON" do
    order = []
    first = StateGraph::Tool.new(name: "first") { |args| order << "first"; { val: args["x"] } }
    second = StateGraph::Tool.new(name: "second") { |_args| order << "second"; "plain" }
    node = described_class.new(tools: [ first, second ])

    output = node.call(state_with({ id: "1", name: "first", arguments: { "x" => 7 } }, { id: "2", name: "second" }))
    tool_msgs = output.state.messages[1..]

    expect(order).to eq([ "first", "second" ])
    expect(tool_msgs.map { |m| [ m.role, m.tool_call_id, m.content ] }).to eq([ [ :tool, "1", '{"val":7}' ], [ :tool, "2", "plain" ] ])
  end

  it "supports Hash tool shorthand, custom readers/updaters, and context: forwarding" do
    node = described_class.new(
      tools: { ping: ->(args, context:) { "#{args['msg']}:#{context.node_name}" } },
      messages_reader: ->(s) { s[:log] },
      state_updater: ->(s, msgs) { s.merge(log: s[:log] + msgs) }
    )
    context = StateGraph::Context.new(step_number: 1, node_name: :tools)
    output = node.call({ log: [ StateGraph::Message.assistant("", tool_calls: [ { id: "p1", name: "ping", arguments: { "msg" => "hi" } } ]) ] }, context: context)

    expect(output.state[:log].last.content).to eq("hi:tools")
    expect([ output.metadata[:executed_count], output.metadata[:error_count] ]).to eq([ 1, 0 ])
  end

  it "rejects non-State inputs when custom readers/updaters are not configured" do
    node = described_class.new(tools: { ok: ->(_) { "ok" } })

    expect { node.call({ messages: [] }) }.to raise_error(StateGraph::ConfigurationError, /StateGraph::State/)
  end

  it "returns structured error tool messages on unknown tools and handler failures when handle_tool_errors is true" do
    boom = StateGraph::Tool.new(name: "boom") { |_| raise "kaboom" }
    node = described_class.new(tools: [ boom ])

    output = node.call(state_with({ id: "u1", name: "missing" }, { id: "b1", name: "boom" }))
    parsed = output.state.messages[1..].map { |m| JSON.parse(m.content) }

    expect(parsed.map { |p| p["error_type"] }).to eq([ "StateGraph::UnknownToolError", "RuntimeError" ])
    expect(output.metadata[:error_count]).to eq(2)
  end

  it "supports handle_tool_errors: false, selective error classes, and custom error_formatter" do
    failing = StateGraph::Tool.new(name: "fail") { |_| raise ArgumentError, "bad arg" }
    strict_node = described_class.new(tools: [ failing ], handle_tool_errors: false)
    selective = described_class.new(
      tools: [ failing ],
      handle_tool_errors: [ StateGraph::UnknownToolError ],
      error_formatter: ->(err, tc) { "#{tc.name}:#{err.class}" }
    )

    expect { strict_node.call(state_with({ id: "1", name: "fail" })) }.to raise_error(ArgumentError, "bad arg")
    expect { selective.call(state_with({ id: "1", name: "fail" })) }.to raise_error(ArgumentError, "bad arg")
    expect(selective.call(state_with({ id: "2", name: "nope" })).state.last_message.content).to eq("nope:StateGraph::UnknownToolError")
  end

  it "surfaces malformed_arguments as a SchemaValidationError tool message" do
    node = described_class.new(tools: { lookup: ->(args) { args } })
    bad_call = StateGraph::ToolCall.new(id: "m1", name: "lookup", metadata: { "malformed_arguments" => "{broken" })

    output = node.call(state_with(bad_call))
    payload = JSON.parse(output.state.last_message.content)

    expect(payload["error_type"]).to eq("StateGraph::SchemaValidationError")
    expect(payload["tool"]).to eq("lookup")
  end

  it "omits raw tool arguments and outputs from StepOutput telemetry metadata" do
    node = described_class.new(tools: { secret: ->(_args) { "super-secret-value" } })
    metadata = node.call(state_with({ id: "s1", name: "secret", arguments: { "token" => "top-secret" } })).metadata

    expect(metadata[:tool_calls].first.keys).to contain_exactly(:id, :name, :status, :duration_ms)
    expect(metadata.inspect).not_to include("top-secret")
    expect(metadata.inspect).not_to include("super-secret-value")
  end

  it "returns a safe no-op StepOutput when there are no pending tool calls" do
    node = described_class.new(tools: { ok: ->(_) { "ok" } })

    expect(node.call(StateGraph::State.new).metadata).to eq({ tool_calls: [], executed_count: 0, error_count: 0 })
    expect(node.call(StateGraph::State.new(messages: [ StateGraph::Message.user("hi") ])).metadata[:executed_count]).to eq(0)
  end

  it "stays frozen and thread-safe across concurrent calls" do
    node = described_class.new(tools: { echo: ->(args) { args["n"] } })
    results = Array.new(8) do |idx|
      Thread.new { node.call(state_with({ id: "c#{idx}", name: "echo", arguments: { "n" => idx } })).state.last_message.content }
    end.map(&:value)

    expect(node.frozen?).to be(true)
    expect(results.map(&:to_i).sort).to eq((0..7).to_a)
  end

  it "fails fast before running tool handlers when state_updater is missing for custom state" do
    ran = false
    node = described_class.new(tools: { side_effect: ->(_) { ran = true } }, messages_reader: ->(s) { s[:log] })
    custom = { log: [ StateGraph::Message.assistant("", tool_calls: [ { id: "c1", name: "side_effect" } ]) ] }

    expect { node.call(custom) }.to raise_error(StateGraph::ConfigurationError, /state_updater/)
    expect(ran).to be(false)
  end

  it "validates tools, hash key mismatches, duplicates, and handle_tool_errors classes" do
    decl_only = StateGraph::Tool.new(name: "decl")
    exec_tool = StateGraph::Tool.new(name: "real") { |_| "ok" }

    expect { described_class.new(tools: []) }.to raise_error(StateGraph::ConfigurationError, /non-empty/)
    expect { described_class.new(tools: [ decl_only ]) }.to raise_error(StateGraph::ConfigurationError, /no executable handler/)
    expect { described_class.new(tools: { alias: exec_tool }) }.to raise_error(StateGraph::ConfigurationError, /does not match Tool#name/)
    expect { described_class.new(tools: [ exec_tool ], handle_tool_errors: [ String ]) }.to raise_error(StateGraph::ConfigurationError, /StandardError/)
  end
end
