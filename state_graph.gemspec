require_relative "lib/state_graph/version"

Gem::Specification.new do |spec|
  spec.name = "state_graph"
  spec.version = StateGraph::VERSION
  spec.authors = [ "Jake Kaad" ]
  spec.email = [ "kaadalac@gmail.com" ]

  spec.summary = "Pure-Ruby, zero-DSL state graph orchestration for structured LLM and deterministic workflows"
  spec.description = "Lightweight, zero-dependency Ruby state graph execution engine featuring immutable state, " \
                     "durable checkpointing (MemorySaver, Postgres, Redis), native human-in-the-loop interrupt/resume, " \
                     "conditional routing with Mermaid export, schema-validated reflection retries, " \
                     "ReAct tool calling with provider reasoning signatures, and RBS type signatures."
  spec.homepage = "https://github.com/JakeKaad/state_graph"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3.0"

  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "documentation_uri" => "#{spec.homepage}#readme",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir.chdir(__dir__) do
    Dir.glob("lib/**/*.rb") + Dir.glob("sig/**/*.rbs") + %w[README.md LICENSE CHANGELOG.md]
  end.sort
  spec.extra_rdoc_files = %w[README.md LICENSE CHANGELOG.md]
  spec.require_paths = [ "lib" ]
end
