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

  def extract_readme_ruby_example(heading)
    readme = File.read(File.join(gem_root, "README.md"), encoding: "UTF-8")
    pattern = /^#{Regexp.escape(heading)}\n.*?^```ruby\n(.*?)^```/m
    match = readme.match(pattern)
    raise "Could not find Ruby example under #{heading.inspect}" unless match

    match[1]
  end

  def run_isolated_example(code, filename)
    stdout = StringIO.new
    previous_stdout = $stdout
    $stdout = stdout
    Module.new.module_eval(code, filename, 1)
    stdout.string
  ensure
    $stdout = previous_stdout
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

  it "packages lib, sig, README, LICENSE, and CHANGELOG without dev files" do
    expect(gemspec.files).to include("lib/state_graph.rb", "sig/state_graph.rbs", "README.md", "LICENSE", "CHANGELOG.md")
    expect(gemspec.files.grep(/\A(spec|\.github)\//)).to be_empty
    expect(gemspec.files).not_to include("Gemfile", "Rakefile")
  end

  it "executes the README cyclic Draft/Critic/Revise workflow with retry and Mermaid export" do
    code = extract_readme_ruby_example("## Runnable Example: Cyclic Draft / Critic / Revise Workflow")
    output = run_isolated_example(code, "readme_draft_critic.rb")

    expect(output).to include("Completed: true", "Revisions: 2", "Total tokens: 414", "flowchart TD")
  end

  it "executes the README ReAct tool-calling workflow preserving thinking signatures" do
    code = extract_readme_ruby_example("## Runnable Example: ReAct Tool-Calling Loop & Reasoning Signatures")
    output = run_isolated_example(code, "readme_react_agent.rb")

    expect(output).to include("22°C", "[REDACTED]", "167")
  end

  it "executes the README checkpointing and time-travel history example" do
    code = extract_readme_ruby_example("## Checkpointing & Time-Travel History")
    output = run_isolated_example(code, "readme_checkpointing.rb")

    expect(output).to include("20", "false", "50")
  end

  it "executes the README human-in-the-loop interrupt and resume example" do
    code = extract_readme_ruby_example("## Human-in-the-Loop Interrupts & Resume")
    output = run_isolated_example(code, "readme_hitl.rb")

    expect(output).to include("true", "Revised launch update for v0.2.0")
  end
end
