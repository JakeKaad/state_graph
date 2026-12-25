require "spec_helper"

RSpec.describe StateGraph::StreamEvent do
  it "normalizes timestamp to UTC and freezes data" do
    local_time = Time.new(2026, 12, 25, 10, 0, 0, "-05:00")
    event = described_class.new(type: :token, data: { chunk: "hi" }, timestamp: local_time)

    expect(event.timestamp.utc?).to be(true)
    expect(event.timestamp).to eq(local_time.getutc)
    expect(event.data.frozen?).to be(true)
  end

  it "rejects invalid type, non-Hash data, and non-Time timestamp with ConfigurationError" do
    expect { described_class.new(type: :bogus) }.to raise_error(StateGraph::ConfigurationError, /Invalid StreamEvent type/)
    expect { described_class.new(type: :token, data: nil) }.to raise_error(StateGraph::ConfigurationError, /data must be a Hash/)
    expect { described_class.new(type: :token, timestamp: "x") }
      .to raise_error(StateGraph::ConfigurationError, /timestamp must be a Time/)
  end
end
