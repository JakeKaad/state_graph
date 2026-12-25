require "rubygems"
require "rubygems/user_interaction"
require "stringio"

RSpec.describe "state_graph OSS packaging" do # rubocop:disable RSpec/DescribeClass
  let(:gem_root) { File.expand_path("../..", __dir__) }
  let(:gemspec_path) { File.join(gem_root, "state_graph.gemspec") }
  let(:gemspec) { Gem::Specification.load(gemspec_path) }

  def validate_with_captured_warnings(spec, root_dir)
    out = StringIO.new
    err = StringIO.new
    ui = Gem::StreamUI.new(StringIO.new, out, err)
    Gem::DefaultUserInteraction.use_ui(ui) do
      Dir.chdir(root_dir) { spec.validate(true) }
    end
    err.string
  end

  def extract_readme_block(filename, heading, lang)
    content = File.read(File.join(gem_root, filename), encoding: "UTF-8")
    pattern = /^#{Regexp.escape(heading)}\n.*?^```#{Regexp.escape(lang)}\n(.*?)^```/m
    match = content.match(pattern)
    raise "Could not find #{lang} block under #{heading.inspect} in #{filename}" unless match

    match[1]
  end

  def run_isolated_example(code, filename)
    stdout = StringIO.new
    previous_stdout = $stdout
    $stdout = stdout
    value = Module.new.module_eval(code, filename, 1)
    [ stdout.string, value ]
  ensure
    $stdout = previous_stdout
  end

  def conditional_mermaid_graph
    noop = ->(state) { state }
    StateGraph::Graph.new(
      entry: :draft,
      nodes: { draft: noop, review: noop, publish: noop },
      edges: {
        draft: :review,
        review: { target: ->(_state) { :approved }, targets: { approved: :publish, revise: :draft } },
        publish: StateGraph::FINISH
      }
    )
  end

  it "validates the gemspec with zero warnings and zero runtime dependencies" do
    warnings = validate_with_captured_warnings(gemspec, gem_root)

    expect(warnings).to eq("")
    expect(gemspec.runtime_dependencies).to be_empty
    expect(gemspec.required_ruby_version).to be_satisfied_by(Gem::Version.new("3.3.0"))
  end

  it "declares complete OSS metadata including MFA requirement" do
    expect(gemspec.name).to eq("state_graph")
    expect(gemspec.version).to eq(Gem::Version.new(StateGraph::VERSION))
    expect(gemspec.license).to eq("MIT")
    expect(gemspec.metadata["rubygems_mfa_required"]).to eq("true")
  end

  it "packages lib, sig, README, LICENSE, and CHANGELOG without dev or example files" do
    expect(gemspec.files).to include("lib/state_graph.rb", "sig/state_graph.rbs", "README.md", "LICENSE", "CHANGELOG.md")
    expect(gemspec.files.grep(/\A(spec|\.github|examples|script)\//)).to be_empty
    expect(gemspec.files).not_to include("Gemfile", "Rakefile")
  end

  it "executes the README Quick Example" do
    code = extract_readme_block("README.md", "## Quick Example", "ruby")
    _output, value = run_isolated_example(code, "readme_quick_example.rb")

    expect(value).to be(true)
  end

  it "matches the README rendered Mermaid block to MermaidExporter output" do
    mermaid = extract_readme_block("README.md", "## Conditional Target Maps & Mermaid Export", "mermaid")

    expect(mermaid.strip).to eq(conditional_mermaid_graph.to_mermaid(direction: "TD"))
  end

  it "executes the README cyclic Draft/Critic/Revise workflow with retry and Mermaid export" do
    code = extract_readme_block("README.md", "## Runnable Example: Cyclic Draft / Critic / Revise Workflow", "ruby")
    output, = run_isolated_example(code, "readme_draft_critic.rb")

    expect(output).to include("Completed: true", "Revisions: 2", "Wanted to share our latest update.", "flowchart TD")
  end

  it "executes the README ReAct tool-calling workflow preserving thinking signatures" do
    code = extract_readme_block("README.md", "## Runnable Example: ReAct Tool-Calling Loop & Reasoning Signatures", "ruby")
    output, = run_isolated_example(code, "readme_react_agent.rb")

    expect(output).to include("22°C", "anthropic", "[REDACTED]")
  end

  it "executes the README checkpointing and time-travel history example" do
    code = extract_readme_block("README.md", "## Checkpointing & Time-Travel History", "ruby")
    output, = run_isolated_example(code, "readme_checkpointing.rb")

    expect(output).to include("20", "false", "50")
  end

  it "executes the README human-in-the-loop interrupt and resume example" do
    code = extract_readme_block("README.md", "## Human-in-the-Loop Interrupts & Resume", "ruby")
    output, = run_isolated_example(code, "readme_hitl.rb")

    expect(output).to include("true", "Revised launch update for v0.2.0")
  end

  {
    "draft_critic" => "Total tokens: 414",
    "react_agent" => "Total tokens: 167",
    "checkpointing" => "Forked receipt: Order ORD-101: $54.00",
    "human_in_the_loop" => "Final amount: 4500",
    "parallel_fan_out" => "Summary: 3 topics (needs_citations)",
    "custom_adapter" => "[StdoutAdapter]"
  }.each do |basename, expected_text|
    it "executes examples/#{basename}.rb and matches its Mermaid diagram in examples/#{basename}.md" do
      code = File.read(File.join(gem_root, "examples", "#{basename}.rb"), encoding: "UTF-8")
      expected_mermaid = extract_readme_block("examples/#{basename}.md", "## Graph Topology", "mermaid").strip
      output, = run_isolated_example(code, "#{basename}.rb")

      expect(output).to include("flowchart TD", expected_mermaid, expected_text)
    end
  end

  it "links every companion example guide and script from examples/README.md" do
    index = File.read(File.join(gem_root, "examples", "README.md"), encoding: "UTF-8")
    expected_links = %w[draft_critic react_agent checkpointing human_in_the_loop parallel_fan_out custom_adapter]
      .flat_map { |name| [ "(#{name}.md)", "(#{name}.rb)" ] }

    expect(index).to include(*expected_links)
  end
end
