require "spec_helper"

RSpec.describe StateGraph::EventEmitter do
  it "returns NULL when sink is nil with no-op emit and nil token_writer" do
    emitter = described_class.for(nil)

    expect(emitter).to equal(described_class::NULL)
    expect(emitter.enabled?).to be(false)
    expect(emitter.token_writer(step_number: 1, node_name: :a)).to be_nil
    expect(emitter.emit(:step_update, step_number: 1, node_name: :a)).to be_nil
  end

  it "emits StreamEvent records and token chunks when a sink is supplied" do
    events = []
    emitter = described_class.for(->(event) { events << event })
    writer = emitter.token_writer(step_number: 2, node_name: :draft, branch_index: 1)

    writer.call("hi")
    emitter.emit(:fan_in, step_number: 2, state: { ok: true })

    expect(events.map(&:type)).to eq([ :token, :fan_in ])
    expect([ events.first.chunk, events.first.data[:branch_index] ]).to eq([ "hi", 1 ])
  end
end
