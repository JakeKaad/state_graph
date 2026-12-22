require "spec_helper"

RSpec.describe StateGraph::Adapters::Scripted do
  let(:sample_request) { StateGraph::Request.new(model: "test-model", messages: [ StateGraph::Message.user("hi") ]) }

  it "normalizes Hash, String, Response, and callable responses with duration_ms" do
    adapter = described_class.new(
      responses: [
        { "action" => "wait" },
        "plain text",
        StateGraph::Response.new(content: "preset", duration_ms: 45),
        ->(_req) { StateGraph::Response.new(content: "timed") }
      ]
    )

    responses = 4.times.map { adapter.complete(sample_request) }

    expect(responses[0].parsed).to eq({ "action" => "wait" })
    expect([ responses[1].content, responses[1].model ]).to eq([ "plain text", "test-model" ])
    expect([ responses[2].content, responses[2].duration_ms ]).to eq([ "preset", 45 ])
    expect(responses[3].duration_ms).to be >= 0
  end

  it "backfills duration_ms for a callable returning a default zero-duration Response" do
    adapter = described_class.new(
      responses: [
        lambda do |_req|
          sleep(0.015)
          StateGraph::Response.new(content: "slow")
        end
      ]
    )

    response = adapter.complete(sample_request)

    expect(response.content).to eq("slow")
    expect(response.duration_ms).to be >= 1
  end

  it "passes AdapterError through untouched" do
    explicit = StateGraph::AdapterError.new("rate limit", retryable: true, status_code: 429)
    adapter = described_class.new(responses: [ explicit ])

    expect { adapter.complete(sample_request) }.to raise_error(StateGraph::AdapterError) do |err|
      expect([ err.retryable?, err.status_code ]).to eq([ true, 429 ])
    end
  end

  it "wraps callable and pre-instantiated StandardErrors like Adapters::Base" do
    adapter = described_class.new(responses: [ ->(_req) { raise IOError, "socket closed" }, RuntimeError.new("boom") ])

    expect { adapter.complete(sample_request) }.to raise_error(
      StateGraph::AdapterError, /Scripted completion failed: socket closed/
    ) { |err| expect(err.cause_error).to be_a(IOError) }
    expect { adapter.complete(sample_request) }.to raise_error(
      StateGraph::AdapterError, /Scripted completion failed: boom/
    ) { |err| expect(err.cause_error).to be_a(RuntimeError) }
  end

  it "raises AdapterError when exhausted or given an unsupported payload type" do
    adapter = described_class.new(responses: [ 123 ])

    expect { adapter.complete(sample_request) }.to raise_error(
      StateGraph::AdapterError, /Unsupported scripted response type: Integer/
    )
    expect { adapter.complete(sample_request) }.to raise_error(
      StateGraph::AdapterError, /exhausted with no remaining responses/
    )
  end

  it "returns frozen snapshots from #requests and stays thread-safe under concurrent calls" do
    adapter = described_class.new(responses: Array.new(32) { |i| { "id" => i } })
    results = Queue.new

    threads = Array.new(8) do |t|
      Thread.new do
        4.times do |j|
          req = StateGraph::Request.new(model: "m-#{t}-#{j}", messages: [ StateGraph::Message.user("hi") ])
          results << adapter.complete(req).parsed.fetch("id")
        end
      end
    end
    threads.each(&:join)

    expect(Array.new(results.size) { results.pop }.sort).to eq((0..31).to_a)
    expect([ adapter.requests.frozen?, adapter.requests.size ]).to eq([ true, 32 ])
  end

  it "normalizes Message, ToolCall, and Array[ToolCall] responses and records tools/tool_choice" do
    call = StateGraph::ToolCall.new(id: "c1", name: "weather", arguments: { "city" => "Rome" })
    thinking = StateGraph::Thinking.new(text: "Plan", signature: "s1", provider: "anthropic")
    tool = StateGraph::Tool.new(name: "weather")
    adapter = described_class.new(responses: [ call, [ call ], StateGraph::Message.assistant("Done", tool_calls: [ call ], thinking: thinking) ])
    req = StateGraph::Request.new(model: "m", messages: [ StateGraph::Message.user("hi") ], tools: [ tool ], tool_choice: :required)

    responses = 3.times.map { adapter.complete(req) }

    expect(responses.map(&:finish_reason)).to eq([ :tool_calls, :tool_calls, :tool_calls ])
    expect([ responses[2].content, responses[2].thinking, responses[2].tool_calls ]).to eq([ "Done", thinking, [ call ] ])
    expect([ adapter.requests.first.tools, adapter.requests.first.tool_choice ]).to eq([ [ tool ], :required ])
  end

  it "rejects non-ToolCall Arrays and non-assistant Messages as unsupported scripted responses" do
    array_adapter = described_class.new(responses: [ [ "not-a-tool-call" ] ])
    user_msg_adapter = described_class.new(responses: [ StateGraph::Message.user("nope") ])

    expect { array_adapter.complete(sample_request) }.to raise_error(
      StateGraph::AdapterError, /Unsupported scripted response type: Array/
    )
    expect { user_msg_adapter.complete(sample_request) }.to raise_error(
      StateGraph::AdapterError, /role :assistant/
    )
  end
end
