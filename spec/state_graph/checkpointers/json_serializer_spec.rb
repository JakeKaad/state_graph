require "spec_helper"

RSpec.describe StateGraph::Checkpointers::JsonSerializer do
  let(:serializer) { described_class.new }

  it "round-trips StateGraph::State with messages, tool calls, thinking, and usage" do
    thinking = StateGraph::Thinking.build(text: "plan", signature: "sig-xyz", provider: "anthropic", model: "claude")
    tool_call = StateGraph::ToolCall.new(id: "tc-1", name: "lookup", arguments: { q: "ruby" }, metadata: { slot: 1 })
    messages = [
      StateGraph::Message.system("Be concise."),
      StateGraph::Message.user("Check docs"),
      StateGraph::Message.assistant("Calling", tool_calls: [ tool_call ], thinking: thinking),
      StateGraph::Message.tool("Result", tool_call_id: "tc-1")
    ]
    original = StateGraph::State.new(messages: messages, data: { usage: StateGraph::Usage.new(input_tokens: 12, output_tokens: 4) })

    expect(serializer.load(serializer.dump(original))).to eq(original)
  end

  it "preserves Symbol vs String keys, nanosecond Times, and literal __sg_type__ keys" do
    timestamp = Time.at(1_700_000_000, 123_456_789, :nanosecond).utc
    original = {
      :sym => "symbol_key",
      "str" => "string_key",
      "__sg_type__" => "Symbol",
      "value" => "not_a_symbol",
      "at" => timestamp
    }

    restored = serializer.load(serializer.dump(original))

    expect(restored).to eq(original)
    expect(restored["__sg_type__"]).to eq("Symbol")
    expect(restored["at"].nsec).to eq(123_456_789)
  end

  it "supports direct to_json, JSON.generate, and State.from_h with nested Usage" do
    tool_call = StateGraph::ToolCall.new(id: "tc-1", name: "lookup", arguments: { "q" => "ruby" })
    thinking = StateGraph::Thinking.build(text: "think", signature: "sig")
    message = StateGraph::Message.assistant("hi", tool_calls: [ tool_call ], thinking: thinking)
    usage = StateGraph::Usage.new(input_tokens: 10, output_tokens: 5)
    state = StateGraph::State.new(messages: [ message ], data: { usage: usage, "count" => 3 })

    restored = StateGraph::State.from_h(JSON.parse(state.to_json))

    expect(restored[:usage]).to eq(usage)
    expect(restored.messages).to eq([ message ])
    expect(JSON.parse(JSON.generate([ state ]))).to eq([ JSON.parse(state.to_json) ])
  end

  it "accepts ActiveSupport-style options Hash in #as_json without crashing" do
    thinking = StateGraph::Thinking.new(provider: "anthropic")
    tool_call = StateGraph::ToolCall.new(id: "tc-1", name: "lookup")
    message = StateGraph::Message.assistant("hi", tool_calls: [ tool_call ], thinking: thinking)
    state = StateGraph::State.new(messages: [ message ])

    expect(state.as_json({})).to include("__sg_type__" => "State")
    expect(message.as_json(only: [ :role ])).to include("__sg_type__" => "Message")
    expect(serializer.load(serializer.dump(thinking))).to eq(thinking)
  end

  it "round-trips allowlisted custom Data.define structs" do
    data_class = stub_const("CustomWorkflowState", Data.define(:step, :tags))
    typed_serializer = described_class.new(types: [ data_class ])
    original = data_class.new(step: :review, tags: [ "urgent" ])

    expect(typed_serializer.load(typed_serializer.dump(original))).to eq(original)
  end

  it "round-trips allowlisted OO POROs with nested Symbols and Times" do
    poro_class = stub_const("CustomPoroState", Class.new do
      attr_reader :kind, :at

      def initialize(kind:, at:) = (@kind = kind; @at = at)
      def as_json = { "kind" => kind, "at" => at }
      def self.from_h(hash) = new(kind: hash.fetch("kind"), at: hash.fetch("at"))
    end)
    at = Time.at(1_700_000_000, 42, :nanosecond).utc
    typed_serializer = described_class.new(types: [ poro_class ])
    restored = typed_serializer.load(typed_serializer.dump(poro_class.new(kind: :ready, at: at)))

    expect([ restored.kind, restored.at ]).to eq([ :ready, at ])
  end

  it "preserves registered subclasses of StateGraph::State on load" do
    sub_class = stub_const("CustomSubState", Class.new(StateGraph::State))
    typed_serializer = described_class.new(types: [ sub_class ])
    original = sub_class.new(messages: [ StateGraph::Message.user("hi") ], data: { step: 1 })
    restored = typed_serializer.load(typed_serializer.dump(original))

    expect(restored.class).to eq(sub_class)
    expect(restored.data).to eq(step: 1)
  end

  it "rejects malformed Symbol and Time tags with CheckpointError" do
    bad_symbol = JSON.generate("__sg_type__" => "Symbol", "value" => 123)
    bad_time = JSON.generate("__sg_type__" => "Time", "sec" => 1e100, "nsec" => 0)

    expect { serializer.load(bad_symbol) }.to raise_error(StateGraph::CheckpointError, /Symbol value/)
    expect { serializer.load(bad_time) }.to raise_error(StateGraph::CheckpointError, /Time sec and nsec/)
  end

  it "rejects unallowlisted objects on dump and tampered classes or invalid JSON on load" do
    tampered = JSON.generate("__sg_type__" => "Data", "class" => "Kernel", "members" => {})

    expect { serializer.dump(Object.new) }.to raise_error(StateGraph::CheckpointError, /Unsupported value/)
    expect { serializer.load(tampered) }.to raise_error(StateGraph::CheckpointError, /Unregistered Data class/)
    expect { serializer.load("{not json") }.to raise_error(StateGraph::CheckpointError, /Failed to deserialize/)
    expect { serializer.load(123) }.to raise_error(StateGraph::CheckpointError, /JSON String/)
  end

  it "round-trips StateGraph::Prompt out of the box" do
    prompt = StateGraph::Prompt.new(
      system_instructions: [ "Be concise." ],
      messages: [ StateGraph::Message.user("Hello") ]
    )

    expect(serializer.load(serializer.dump(prompt))).to eq(prompt)
    expect(StateGraph::Prompt.from_h(JSON.parse(prompt.to_json))).to eq(prompt)
  end

  it "serializes frozen non-UTC Time without mutating or raising FrozenError" do
    local_time = Time.new(2026, 12, 24, 12, 0, 0, "-08:00")
    frozen_time = local_time.dup.freeze
    restored = serializer.load(serializer.dump({ "at" => frozen_time, "mut" => local_time }))

    expect([ restored["at"].utc?, restored["at"] ]).to eq([ true, frozen_time.getutc ])
    expect(local_time.utc_offset).to eq(-28_800)
  end

  it "round-trips allowlisted Data.define structs that override #to_h with compact" do
    compact_class = stub_const("CompactCustomData", Data.define(:a, :b) do
      def to_h = super.compact
    end)
    typed_serializer = described_class.new(types: [ compact_class ])
    original = compact_class.new(a: 1, b: nil)

    expect(typed_serializer.load(typed_serializer.dump(original))).to eq(original)
  end

  it "rejects anonymous or non-Data classes in types:" do
    expect { described_class.new(types: [ String ]) }
      .to raise_error(StateGraph::ConfigurationError, /Data\.define/)
    expect { described_class.new(types: [ Data.define(:x) ]) }
      .to raise_error(StateGraph::ConfigurationError, /Data\.define/)
  end
end
