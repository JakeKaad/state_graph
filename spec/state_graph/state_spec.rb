require "spec_helper"

RSpec.describe StateGraph::State do
  let(:user_msg) { StateGraph::Message.user("Hello") }
  let(:thinking) { StateGraph::Thinking.new(text: "Plan", signature: "sig-1", provider: "anthropic") }

  it "stores deep-frozen messages and normalized symbol-keyed data" do
    state = described_class.new(messages: [ user_msg ], data: { "tenant" => "acme", "tags" => [ "vip" ] })

    expect([ state.messages.frozen?, state.data.frozen?, state[:tags].frozen? ]).to eq([ true, true, true ])
    expect([ state[:tenant], state["tenant"], state[:tags] ]).to eq([ "acme", "acme", [ "vip" ] ])
  end

  it "appends messages immutably, exposes last_message, and collects thinking" do
    assistant = StateGraph::Message.assistant("Hi", thinking: thinking)
    initial = described_class.new(messages: user_msg)
    updated = initial.append_messages([ assistant ])

    expect([ initial.messages.size, updated.messages.size ]).to eq([ 1, 2 ])
    expect([ updated.last_message, updated.thinking ]).to eq([ assistant, [ thinking ] ])
  end

  it "merges symbol-normalized data immutably via merge_data" do
    initial = described_class.new(data: { step: 1 })
    updated = initial.merge_data({ "step" => 2, "note" => "ok" })

    expect([ initial[:step], updated[:step], updated[:note] ]).to eq([ 1, 2, "ok" ])
  end

  it "rejects non-Message entries and non-Hash data or updates" do
    expect { described_class.new(messages: [ "bad" ]) }.to raise_error(StateGraph::ConfigurationError, /StateGraph::Message/)
    expect { described_class.new(data: "bad") }.to raise_error(StateGraph::ConfigurationError, /Hash/)
    expect { described_class.new.append_messages("bad") }.to raise_error(StateGraph::ConfigurationError, /StateGraph::Message/)
    expect { described_class.new.merge_data("bad") }.to raise_error(StateGraph::ConfigurationError, /Hash/)
  end
end
