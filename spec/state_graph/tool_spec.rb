require "spec_helper"

RSpec.describe StateGraph::Tool do
  it "supports schema-only declarations without a handler and deep-freezes parameters" do
    tool = described_class.new(name: :search, description: "Search docs", parameters: { "type" => "object", "required" => [ "q" ] })

    expect([ tool.name, tool.executable?, tool.parameters.frozen?, tool.parameters["required"].frozen? ]).to eq([ "search", false, true, true ])
    expect { tool.call({ "q" => "ruby" }) }.to raise_error(StateGraph::ConfigurationError, /no executable handler/)
  end

  it "accepts handler: or &block and rejects supplying both" do
    with_handler = described_class.new(name: "add", handler: ->(args) { args["a"] + args["b"] })
    with_block = described_class.new(name: "sub") { |args| args["a"] - args["b"] }

    expect(with_handler.call({ "a" => 2, "b" => 3 })).to eq(5)
    expect(with_block.call({ "a" => 5, "b" => 2 })).to eq(3)
    expect do
      described_class.new(name: "dup", handler: ->(_) { nil }) { |_| nil }
    end.to raise_error(StateGraph::ConfigurationError, /either handler: or a block/)
  end

  it "forwards optional context: via Callable and coerces StateGraph::Schema parameters" do
    schema = StateGraph::Schema.new(name: "ctx_schema", json_schema: { "type" => "object", "properties" => {} }, parser: ->(v) { v })
    tool = described_class.new(name: "ctx", parameters: schema) { |args, context:| [ args["k"], context&.node_name ] }
    context = StateGraph::Context.new(step_number: 1, node_name: :tools)

    expect(tool.parameters).to eq({ "type" => "object", "properties" => {} })
    expect(tool.call({ "k" => "v" }, context: context)).to eq([ "v", :tools ])
  end

  it "coerces Hashes and validates name, parameters, and handler" do
    coerced = described_class.coerce({ "name" => "ping", "description" => "Ping" })

    expect([ coerced.name, coerced.description, coerced.executable? ]).to eq([ "ping", "Ping", false ])
    expect { described_class.new(name: "  ") }.to raise_error(StateGraph::ConfigurationError, /name/)
    expect { described_class.new(name: "bad", parameters: "nope") }.to raise_error(StateGraph::ConfigurationError, /parameters/)
    expect { described_class.new(name: "bad", handler: "nope") }.to raise_error(StateGraph::ConfigurationError, /#call/)
  end
end
