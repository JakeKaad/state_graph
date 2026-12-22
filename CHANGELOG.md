# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-22

### Added
- **Zero-DSL Core Graph Engine:** `StateGraph::Graph`, `Runner`, `Entry`, `Node`, `Edge`, `Context`, `StepOutput`, `TraceStep`, `RunResult`, `FINISH`, and bounded `max_steps` execution.
- **Conditional Target Maps & Mermaid Export:** `targets:` declarations on conditional edges (`Array` allowlist and strict `Hash` `path_map`) validated eagerly at graph construction and enforced at runtime, paired with `Graph#to_mermaid` (`MermaidExporter`).
- **Observability & Lifecycle Hooks:** Onion-ordered `around_step` hooks wrapping node execution, isolated post-step `observers` with `on_observer_error`, UTC `started_at`/`finished_at` timestamps, and monotonic `duration_ms` telemetry.
- **Structured Outputs & Reflection Retries:** `StateGraph::StructuredNode`, `Prompt`, `Schema`, and `SchemaValidator` pairing JSON Schema hashes with consumer parser callables, direct `JSON.parse` with fenced-block fallback, and truncation-aware reflection retries up to `max_retries`.
- **ReAct Tool Calling & Reasoning Signatures:** `StateGraph::State`, `Agent`, `Tool`, `ToolCall`, `ToolNode`, `ToolsCondition`, and normalized `Thinking` metadata preserving opaque reasoning signatures across Claude, GPT, and Gemini turns while redacting signatures in `#inspect`.
- **Adapter Architecture:** Template Method base class `StateGraph::Adapters::Base` with optional capability codec Null Objects (`Thinking`, `Tools`, `Usage`, `Errors`), lazy optional `Adapters::RubyLLM` (`ruby_llm ~> 2.0`), thread-safe `Adapters::Scripted`, and 1-method `#complete(request)` duck-type support.
- **Explicit Error Taxonomy & Telemetry:** `Error`, `ConfigurationError`, `UnknownToolError`, `MaxStepsExceededError`, `NodeExecutionError`, `RoutingError`, `AdapterError`, `SchemaValidationError`, and `ValidationExhaustedError`, preserving `#cause` and completed-node `Usage` via `TraceTelemetry`.
- **RBS Type Signatures:** Complete `sig/` signatures verified by Steep and packaged inside the gem.
- **OSS Release & Compatibility:** MIT-licensed zero-dependency RubyGems package tested across Ruby 3.3, 3.4, and 4.0, with runnable offline Draft/Critic and ReAct examples in README.md.

[Unreleased]: https://github.com/JakeKaad/state_graph/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/JakeKaad/state_graph/releases/tag/v0.1.0
