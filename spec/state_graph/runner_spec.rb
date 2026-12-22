require "spec_helper"

RSpec.describe StateGraph::Runner do
  let(:workflow_state) { Data.define(:count, :log) }

  let(:increment_node) do
    lambda do |state, context:|
      next_state = state.with(count: state.count + 1, log: state.log + [ "step_#{context.step_number}" ])
      StateGraph::StepOutput.new(
        state: next_state,
        metadata: { usage: StateGraph::Usage.new(input_tokens: 10, output_tokens: 5) }
      )
    end
  end

  let(:loop_graph) do
    StateGraph::Graph.new(
      entry: :increment,
      nodes: { increment: increment_node, finalize: ->(state) { state.with(log: state.log + [ "done" ]) } },
      edges: { increment: ->(state) { state.count >= 2 ? :finalize : :increment } }
    )
  end

  it "executes multi-step graphs with conditional loops, immutable state, and telemetry" do
    observed = []
    result = described_class.new(graph: loop_graph, observers: [ ->(step) { observed << step } ]).call(
      workflow_state.new(count: 0, log: [])
    )

    expect(result).to be_completed
    expect(result.state).to eq(workflow_state.new(count: 2, log: [ "step_1", "step_2", "done" ]))
    expect(result.trace.map(&:node_name)).to eq([ :increment, :increment, :finalize ])
    expect(result.total_usage).to eq(StateGraph::Usage.new(input_tokens: 20, output_tokens: 10))
  end

  it "raises MaxStepsExceededError when a cycle exceeds max_steps" do
    graph = StateGraph::Graph.new(
      entry: :loop,
      nodes: { loop: ->(state) { state } },
      edges: { loop: :loop },
      max_steps: 3
    )

    expect { described_class.new(graph: graph).call({}) }.to raise_error(StateGraph::MaxStepsExceededError) do |err|
      expect(err.max_steps).to eq(3)
      expect(err.trace.size).to eq(3)
    end
  end

  it "records a failed TraceStep and raises NodeExecutionError carrying state, trace, and cause" do
    graph = StateGraph::Graph.new(
      entry: :boom,
      nodes: { boom: ->(_state) { raise RuntimeError, "downstream failure" } }
    )

    observed = []
    runner = described_class.new(graph: graph, observers: [ ->(step) { observed << step } ])

    expect { runner.call({ seed: 1 }) }.to raise_error(StateGraph::NodeExecutionError, /downstream failure/) do |err|
      expect([ err.node_name, err.state, err.trace.map(&:status), err.cause.class ]).to eq([ :boom, { seed: 1 }, [ :failed ], RuntimeError ])
    end
    expect(observed.map(&:error_class)).to eq([ "RuntimeError" ])
  end

  it "isolates observer failures so they neither abort a run nor mask node errors" do
    reported = []
    handler = ->(error, step) { reported << [ error.message, step.node_name ] }
    flaky = ->(_step) { raise "observer down" }

    ok_graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(state) { state } })
    result = described_class.new(graph: ok_graph, observers: [ flaky ], on_observer_error: handler).call({})
    expect(result).to be_completed

    bad_graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(_state) { raise ArgumentError, "real failure" } })
    runner = described_class.new(graph: bad_graph, observers: [ flaky ], on_observer_error: handler)
    expect { runner.call({}) }.to raise_error(StateGraph::NodeExecutionError, /real failure/)
    expect(reported.size).to eq(2)
  end

  it "returns a failed RunResult with failure telemetry when raise_on_error is false" do
    err = StateGraph::AdapterError.new(
      "rate limit",
      usage: StateGraph::Usage.new(input_tokens: 50, output_tokens: 10),
      retryable: true,
      status_code: 429,
      attempts: 2
    )
    graph = StateGraph::Graph.new(entry: :llm, nodes: { llm: ->(_state) { raise err } })

    result = described_class.new(graph: graph).call({ seed: 1 }, raise_on_error: false)

    expect(result).to be_failed
    expect(result.state).to eq({ seed: 1 })
    expect(result.total_usage).to eq(StateGraph::Usage.new(input_tokens: 50, output_tokens: 10))
    expect(result.trace.first.metadata.slice(:retryable, :status_code, :attempts)).to eq({ retryable: true, status_code: 429, attempts: 2 })
  end

  it "captures provider and finish_reason on ValidationExhaustedError trace metadata" do
    err = StateGraph::ValidationExhaustedError.new(
      attempts: 2, last_error: nil, usage: StateGraph::Usage.new, model: "m", provider: "gemini", finish_reason: :max_tokens
    )
    graph = StateGraph::Graph.new(entry: :llm, nodes: { llm: ->(_state) { raise err } })
    result = described_class.new(graph: graph).call({}, raise_on_error: false)

    expect(result.trace.first.metadata.slice(:provider, :finish_reason, :attempts)).to eq(
      { provider: "gemini", finish_reason: :max_tokens, attempts: 2 }
    )
  end

  it "raises RoutingError with completed node trace and post-node state on unknown dynamic target" do
    observed = []
    graph = StateGraph::Graph.new(
      entry: :increment,
      nodes: { increment: increment_node },
      edges: { increment: ->(_state) { :ghost } }
    )
    runner = described_class.new(graph: graph, observers: ->(step) { observed << step })

    expect { runner.call(workflow_state.new(count: 0, log: [])) }.to raise_error(StateGraph::RoutingError, /unknown target/) do |err|
      expect([ err.node_name, err.state.count, err.cause.class ]).to eq([ :increment, 1, StateGraph::ConfigurationError ])
      expect([ err.trace.first.status, err.trace.first.next_node, err.total_usage ]).to eq(
        [ :completed, nil, StateGraph::Usage.new(input_tokens: 10, output_tokens: 5) ]
      )
    end
    expect(observed.map(&:status)).to eq([ :completed ])
  end

  it "returns a failed RunResult with post-node state when a conditional edge raises with raise_on_error: false" do
    graph = StateGraph::Graph.new(
      entry: :increment,
      nodes: { increment: increment_node },
      edges: { increment: ->(_state) { raise KeyError, "missing route key" } }
    )
    result = described_class.new(graph: graph).call(workflow_state.new(count: 0, log: []), raise_on_error: false)

    expect(result).to be_failed
    expect([ result.error.class, result.error.cause.class ]).to eq([ StateGraph::RoutingError, KeyError ])
    expect([ result.state.count, result.total_usage ]).to eq([ 1, StateGraph::Usage.new(input_tokens: 10, output_tokens: 5) ])
    expect([ result.trace.first.status, result.trace.first.next_node ]).to eq([ :completed, nil ])
  end

  it "passes Context to conditional edges that accept context: and accepts a single observer" do
    observed = []
    graph = StateGraph::Graph.new(
      entry: :step,
      nodes: { step: ->(state) { state }, finish: ->(state) { state.merge(done: true) } },
      edges: { step: ->(_state, context:) { context.step_number >= context.metadata[:stop_at] ? :finish : :step } }
    )
    result = described_class.new(graph: graph, observers: ->(step) { observed << step }).call({}, metadata: { stop_at: 2 })

    expect(result).to be_completed
    expect(result.state).to eq({ done: true })
    expect(observed.map(&:node_name)).to eq([ :step, :step, :finish ])
  end

  it "populates UTC started_at and finished_at on TraceStep for completed, failed, and routing-error steps" do
    ok_graph = StateGraph::Graph.new(entry: :ok, nodes: { ok: ->(state) { state } })
    ok_step = described_class.new(graph: ok_graph).call({}).trace.first

    fail_graph = StateGraph::Graph.new(entry: :fail, nodes: { fail: ->(_state) { raise "boom" } })
    fail_step = described_class.new(graph: fail_graph).call({}, raise_on_error: false).trace.first

    route_graph = StateGraph::Graph.new(entry: :r, nodes: { r: ->(s) { s } }, edges: { r: ->(_s) { :ghost } })
    route_step = described_class.new(graph: route_graph).call({}, raise_on_error: false).trace.first

    expect([ ok_step, fail_step, route_step ].all? { |s| s.started_at.utc? && s.finished_at.utc? && s.finished_at >= s.started_at }).to be(true)
  end

  it "normalizes non-UTC timestamps passed directly to TraceStep" do
    local_time = Time.new(2026, 1, 2, 3, 4, 5, "-08:00")
    step = StateGraph::TraceStep.new(step_number: 1, node_name: :a, status: :completed, started_at: local_time, finished_at: local_time + 1)

    expect([ step.started_at.utc?, step.finished_at.utc?, step.started_at ]).to eq([ true, true, local_time.getutc ])
  end

  it "rejects non-callable around_step hooks" do
    graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(state) { state } })

    expect { described_class.new(graph: graph, around_step: :not_callable) }
      .to raise_error(StateGraph::ConfigurationError, /around_step/)
  end

  it "wraps node execution with around_step hooks while preserving return values and observers" do
    events = []
    tracer = Object.new
    def tracer.in_span(_name, &block) = yield
    hook = lambda do |context, state, &step|
      events << [ :before, context.node_name, state[:n] ]
      tracer.in_span("node.#{context.node_name}", &step)
      events << [ :after, context.node_name ]
      :ignored_hook_return
    end
    observed = []
    graph = StateGraph::Graph.new(entry: :inc, nodes: { inc: ->(s) { { n: s[:n] + 1 } } })
    result = described_class.new(graph: graph, observers: ->(step) { observed << step }, around_step: hook).call({ n: 1 })

    expect([ result.state, observed.map(&:node_name) ]).to eq([ { n: 2 }, [ :inc ] ])
    expect(events).to eq([ [ :before, :inc, 1 ], [ :after, :inc ] ])
  end

  it "executes multiple around_step hooks in onion order" do
    events = []
    outer = ->(_ctx, _state, &step) { events << :outer_before; step.call; events << :outer_after }
    class_hook = Class.new do
      def initialize(events) = @events = events
      def call(_ctx, _state) = (@events << :class_before; yield; @events << :class_after)
    end
    graph = StateGraph::Graph.new(entry: :work, nodes: { work: ->(state) { events << :node; state } })

    described_class.new(graph: graph, around_step: [ outer, class_hook.new(events) ]).call({})

    expect(events).to eq([ :outer_before, :class_before, :node, :class_after, :outer_after ])
  end

  it "unwinds node exceptions through around_step hooks and preserves cause and observers" do
    events = []
    observed = []
    hook = lambda do |_ctx, _state, &step|
      events << :span_start
      step.call
    rescue StandardError => e
      events << [ :span_error, e.class ]
      raise
    ensure
      events << :span_end
    end
    graph = StateGraph::Graph.new(entry: :boom, nodes: { boom: ->(_s) { raise ArgumentError, "bad input" } })
    runner = described_class.new(graph: graph, observers: ->(step) { observed << step }, around_step: hook)

    expect { runner.call({}) }.to raise_error(StateGraph::NodeExecutionError) { |err| expect(err.cause).to be_a(ArgumentError) }
    expect([ events, observed.map(&:status) ]).to eq([ [ :span_start, [ :span_error, ArgumentError ], :span_end ], [ :failed ] ])
  end

  it "fails with NodeExecutionError caused by ConfigurationError when an around_step hook does not yield" do
    noop_hook = ->(_ctx, _state) { :swallowed }
    graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(state) { state } })
    runner = described_class.new(graph: graph, around_step: noop_hook)

    expect { runner.call({}) }.to raise_error(StateGraph::NodeExecutionError, /did not yield/) do |err|
      expect(err.cause).to be_a(StateGraph::ConfigurationError)
    end
  end

  it "raises RoutingError with completed TraceStep and usage when a conditional edge violates targets" do
    graph = StateGraph::Graph.new(
      entry: :increment,
      nodes: { increment: increment_node, other: ->(s) { s } },
      edges: { increment: { target: ->(_s) { :other }, targets: [ :increment ] } }
    )

    expect { described_class.new(graph: graph).call(workflow_state.new(count: 0, log: [])) }
      .to raise_error(StateGraph::RoutingError, /undeclared target/) do |err|
        step = err.trace.first
        expect([ step.status, step.started_at.utc?, step.finished_at.utc?, err.total_usage ]).to eq(
          [ :completed, true, true, StateGraph::Usage.new(input_tokens: 10, output_tokens: 5) ]
        )
      end
  end

  it "rejects non-Time timestamps passed to TraceStep" do
    expect { StateGraph::TraceStep.new(step_number: 1, node_name: :a, status: :completed, started_at: "2026-01-01") }
      .to raise_error(StateGraph::ConfigurationError, /started_at must be a Time or nil/)
    expect { StateGraph::TraceStep.new(step_number: 1, node_name: :a, status: :completed, finished_at: 123) }
      .to raise_error(StateGraph::ConfigurationError, /finished_at must be a Time or nil/)
  end

  it "propagates node return value to outer around_step hooks across inner logging hooks" do
    seen = nil
    outer = ->(_ctx, _state, &step) { seen = step.call }
    inner = ->(_ctx, _state, &step) { step.call; :ignored_inner_return }
    output = StateGraph::StepOutput.new(state: { n: 2 }, metadata: { ok: true })
    graph = StateGraph::Graph.new(entry: :a, nodes: { a: ->(_s) { output } })

    result = described_class.new(graph: graph, around_step: [ outer, inner ]).call({ n: 1 })

    expect([ seen, result.state ]).to eq([ output, { n: 2 } ])
  end

  it "raises ConfigurationError mentioning swallowed error when around_step rescues without re-raising" do
    swallow = ->(_ctx, _state, &step) { step.call rescue nil }
    graph = StateGraph::Graph.new(entry: :boom, nodes: { boom: ->(_s) { raise "boom" } })

    expect { described_class.new(graph: graph, around_step: swallow).call({}) }
      .to raise_error(StateGraph::NodeExecutionError, /swallowed an error/) do |err|
        expect(err.cause).to be_a(StateGraph::ConfigurationError)
      end
  end

  it "preserves completed node Usage when an around_step hook fails after yielding" do
    post_yield_boom = ->(_ctx, _state, &step) { step.call; raise RuntimeError, "exporter failed" }
    graph = StateGraph::Graph.new(entry: :increment, nodes: { increment: increment_node })

    expect { described_class.new(graph: graph, around_step: post_yield_boom).call(workflow_state.new(count: 0, log: [])) }
      .to raise_error(StateGraph::NodeExecutionError, /exporter failed/) do |err|
        expect(err.total_usage).to eq(StateGraph::Usage.new(input_tokens: 10, output_tokens: 5))
      end
  end
end
