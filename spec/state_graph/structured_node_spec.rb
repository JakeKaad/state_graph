require "spec_helper"

RSpec.describe StateGraph::StructuredNode do
  let(:state_dto) { Data.define(:account_name, :decision) }
  let(:decision_dto) { Data.define(:channel, :body) }

  let(:schema) do
    StateGraph::Schema.new(
      name: "outreach_decision",
      json_schema: {
        type: "object",
        properties: { channel: { type: "string" }, body: { type: "string" } },
        required: [ "channel", "body" ]
      },
      parser: lambda do |payload|
        case payload
        in { channel: String => channel, body: String => body }
          decision_dto.new(channel: channel, body: body)
        else
          raise ArgumentError, "Missing channel or body"
        end
      end
    )
  end

  let(:prompt_builder) do
    lambda do |state|
      StateGraph::Prompt.new(
        system_instructions: [ "Static playbook rules." ],
        messages: [ StateGraph::Message.user("Draft outreach for #{state.account_name}") ]
      )
    end
  end

  def build_node(adapter:, max_retries: 2, cache: false)
    described_class.new(
      adapter: adapter,
      model: "claude-sonnet",
      schema: schema,
      prompt_builder: prompt_builder,
      state_updater: ->(state, parsed, _response) { state.with(decision: parsed) },
      max_retries: max_retries,
      cache: cache
    )
  end

  context "when first response fails validation and retry succeeds" do
    let(:adapter) do
      StateGraph::Adapters::Scripted.new(
        responses: [
          StateGraph::Response.new(
            content: '{"channel":"email"}',
            model: "claude-sonnet",
            usage: StateGraph::Usage.new(input_tokens: 100, output_tokens: 15, cache_read_tokens: 80),
            duration_ms: 120
          ),
          StateGraph::Response.new(
            content: '{"channel":"email","body":"Checking in on your spring order."}',
            model: "claude-sonnet",
            usage: StateGraph::Usage.new(input_tokens: 140, output_tokens: 25, cache_read_tokens: 80),
            duration_ms: 150
          )
        ]
      )
    end

    it "retries with validation feedback and accumulates token usage" do
      output = build_node(adapter: adapter, max_retries: 2, cache: true).call(
        state_dto.new(account_name: "Acme Market", decision: nil)
      )

      expect(output.state.decision).to eq(decision_dto.new(channel: "email", body: "Checking in on your spring order."))
      expect(output.metadata[:attempts]).to eq(2)
      expect(output.metadata[:usage]).to eq(StateGraph::Usage.new(input_tokens: 240, output_tokens: 40, cache_read_tokens: 160))
      expect(adapter.requests.last.messages.last.content).to include("failed schema validation")
    end
  end

  context "when retries are exhausted" do
    let(:adapter) do
      StateGraph::Adapters::Scripted.new(
        responses: [
          StateGraph::Response.new(content: "not json", usage: StateGraph::Usage.new(input_tokens: 10, output_tokens: 5)),
          StateGraph::Response.new(content: "still bad", usage: StateGraph::Usage.new(input_tokens: 12, output_tokens: 6))
        ]
      )
    end

    it "raises ValidationExhaustedError with total attempts and usage" do
      node = build_node(adapter: adapter, max_retries: 1)

      expect { node.call(state_dto.new(account_name: "Acme", decision: nil)) }.to raise_error(
        StateGraph::ValidationExhaustedError
      ) do |err|
        expect(err.attempts).to eq(2)
        expect(err.usage).to eq(StateGraph::Usage.new(input_tokens: 22, output_tokens: 11))
      end
    end
  end
end
