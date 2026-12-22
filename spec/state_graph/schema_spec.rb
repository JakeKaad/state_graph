require "spec_helper"

RSpec.describe StateGraph::Schema do
  let(:decision_dto) do
    Data.define(:action, :wait_hours, :tags) do
      def self.from_hash(payload)
        case payload
        in { action: String => action, wait_hours: Integer => wait_hours, tags: Array => tags }
          new(action: action, wait_hours: wait_hours, tags: tags)
        else
          raise ArgumentError, "Invalid decision shape"
        end
      end
    end
  end

  let(:schema) do
    described_class.new(
      name: "decision",
      json_schema: {
        type: "object",
        properties: {
          action: { type: "string" },
          wait_hours: { type: "integer" },
          tags: { type: "array", items: { type: "object" } }
        },
        required: [ "action", "wait_hours", "tags" ]
      },
      parser: ->(hash) { decision_dto.from_hash(hash) }
    )
  end

  it "parses a JSON string and recursively symbolizes keys into the target DTO" do
    result = schema.parse('{"action":"send_email","wait_hours":24,"tags":[{"name":"vip"}]}')

    expect(result.action).to eq("send_email")
    expect(result.wait_hours).to eq(24)
    expect(result.tags).to eq([ { name: "vip" } ])
  end

  it "parses a Hash directly without re-parsing JSON" do
    result = schema.parse({ "action" => "wait", "wait_hours" => 72, "tags" => [] })

    expect(result).to eq(decision_dto.new(action: "wait", wait_hours: 72, tags: []))
  end

  it "preserves string keys when symbolize_keys is false" do
    raw_schema = described_class.new(
      name: "raw",
      json_schema: { type: "object" },
      parser: ->(hash) { hash },
      symbolize_keys: false
    )

    expect(raw_schema.parse('{"channel":"email"}')).to eq({ "channel" => "email" })
  end

  it "unwraps single markdown fenced JSON blocks" do
    result = schema.parse("```json\n{\"action\":\"wait\",\"wait_hours\":12,\"tags\":[]}\n```")

    expect(result).to eq(decision_dto.new(action: "wait", wait_hours: 12, tags: []))
  end

  it "extracts fenced JSON blocks wrapped in prose, uppercase tags, CRLF, or untagged fences" do
    prose = "Here is the decision:\r\n```JSON\r\n{\"action\":\"wait\",\"wait_hours\":6,\"tags\":[]}\r\n```\r\nHope this helps!"
    untagged = "Output:\n```\n{\"action\":\"send_email\",\"wait_hours\":0,\"tags\":[]}\n```"
    multi_fence = "Note:\n```\nnot json\n```\nFinal:\n```json\n{\"action\":\"wait\",\"wait_hours\":3,\"tags\":[]}\n```"

    expect(schema.parse(prose)).to eq(decision_dto.new(action: "wait", wait_hours: 6, tags: []))
    expect(schema.parse(untagged)).to eq(decision_dto.new(action: "send_email", wait_hours: 0, tags: []))
    expect(schema.parse(multi_fence)).to eq(decision_dto.new(action: "wait", wait_hours: 3, tags: []))
  end

  it "parses valid raw JSON containing embedded markdown fences without corrupting it" do
    raw = '{"action":"```json\\ninner\\n```","wait_hours":4,"tags":[]}'

    expect(schema.parse(raw)).to eq(decision_dto.new(action: "```json\ninner\n```", wait_hours: 4, tags: []))
  end

  it "raises SchemaValidationError on malformed JSON or pattern mismatch" do
    expect { schema.parse("{not-json") }.to raise_error(StateGraph::SchemaValidationError)
    expect { schema.parse('{"action":"wait","wait_hours":"72","tags":[]}') }.to raise_error(StateGraph::SchemaValidationError)
    expect { schema.parse([ "not_an_object" ]) }.to raise_error(StateGraph::SchemaValidationError)
  end

  it "raises SchemaValidationError on prose without JSON or invalid fenced JSON" do
    expect { schema.parse("Sure, I can help with that!") }.to raise_error(StateGraph::SchemaValidationError)
    expect { schema.parse("Here:\n```json\n{bad}\n```") }.to raise_error(StateGraph::SchemaValidationError)
  end
end
