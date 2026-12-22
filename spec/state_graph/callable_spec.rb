require "spec_helper"
RSpec.describe StateGraph::Callable do
  let(:context) { StateGraph::Context.new(step_number: 1, node_name: :n) }

  def call(callable)
    described_class.call_with_optional_context(callable, :state, context)
  end

  it "passes context to lambdas, callable objects, and Method objects that accept it" do
    holder = Class.new do
      def call(state, context:) = [ state, context.step_number ]
      def named(state, context:) = [ state, context.step_number ]
    end.new

    expect(call(->(state, context:) { [ state, context.step_number ] })).to eq([ :state, 1 ])
    expect(call(holder)).to eq([ :state, 1 ])
    expect(call(holder.method(:named))).to eq([ :state, 1 ])
  end

  it "omits context for callables that do not accept it" do
    holder = Class.new { def plain(state) = state }.new

    expect(call(->(state) { state })).to eq(:state)
    expect(call(holder.method(:plain))).to eq(:state)
  end
end
