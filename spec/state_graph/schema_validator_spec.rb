require "spec_helper"
RSpec.describe StateGraph::SchemaValidator do
  let(:validator) do
    described_class.new(
      type: "object",
      required: [ "channel" ],
      additionalProperties: false,
      properties: {
        channel: { type: "string", enum: [ "email", "sms" ] },
        wait_hours: { type: "integer", minimum: 0, maximum: 100 },
        badge: { type: "string", minLength: 2, maxLength: 10 },
        tags: { type: "array", minItems: 1, maxItems: 3, items: { type: "string" } }
      }
    )
  end

  it "accepts conforming payloads with string or symbol keys" do
    expect(validator.errors_for({ "channel" => "email", "tags" => [ "a" ] })).to be_empty
    expect(validator.errors_for({ channel: "sms", wait_hours: 4, badge: "ok", tags: [ "x" ] })).to be_empty
  end

  it "reports type, enum, required, item, and additional-property violations" do
    errors = validator.errors_for({ "channel" => "fax", "wait_hours" => "72", "tags" => [ 1 ], "x" => 1 })

    expect(errors).to include(a_string_matching(/channel must be one of/), a_string_matching(/wait_hours expected integer/))
    expect(errors).to include(a_string_matching(/tags\[0\] expected string/), a_string_matching(/unexpected property 'x'/))
    expect(validator.errors_for({})).to eq([ "$ is missing required property 'channel'" ])
  end

  it "reports numeric, string length, and array item bounds violations" do
    errors = validator.errors_for({ channel: "email", wait_hours: -1, badge: "x", tags: [] })

    expect(errors).to include(
      "$.wait_hours must be >= 0",
      "$.badge length must be >= 2",
      "$.tags must have at least 1 items"
    )
  end
end
