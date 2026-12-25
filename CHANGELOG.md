# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.3.0] - 2026-12-25

### Added
- **Streaming `Enumerator` & Token Events:** Added `Runner#stream` and `Runner#stream_resume` (returning a lazy `Enumerator` without a block or executing inline and returning `RunResult` with a block), immutable `StateGraph::StreamEvent` (`:token`, `:step_update`, `:fan_in`, `:interrupt`, `:error`, `:run_complete`), and `Context#emit_token` / `#streaming?`. Threaded parallel fan-out drains tokens on the caller thread/Fiber so `enum_for` never hits `FiberError`.
- **Parallel Fan-Out (`Send`) & Bounded Pool:** Added immutable JSON-serializable `StateGraph::Send(node_name:, state:)`, static `Array` fan-out edges with Mermaid export, conditional routers returning `Send` or `Array[Send | Symbol | String]`, and `Runner.new(..., max_concurrency: 4)` backed by a zero-dependency bounded thread pool (`max_concurrency: 1` runs inline sequentially).
- **State Reducers & `on_conflict` Hook:** Added `StateGraph::Reducer` (`REPLACE`, `APPEND`, `MERGE`, and whole-state `merge:` callable) with deterministic dispatch-order reduction across `Hash`, `StateGraph::State` (prefix-diff message append), and `Data.define` states, plus configurable `on_conflict:` (`RAISE` default matching LangGraph's one-write-per-step rule, `LAST_WRITE_WINS`, `FIRST_WRITE_WINS`, or any custom `#call(conflict)` receiving `Reducer::Conflict` / `Reducer::Write`).
- **Fan-Out Error & Checkpoint Support:** Added `StateGraph::ReducerError` (preserving `#cause`, `Conflict`, and completed branch `Usage` telemetry) and `Checkpoint#pending_targets` storing fan-out frontiers inside existing metadata with `"Send"` registered in `JsonCodec` and `Checkpointers::JsonSerializer` (zero DB/Redis schema changes).

### Changed
- Reducer delta semantics: only `Reducer::APPEND` receives appended elements (unchanged input prefix stripped); `REPLACE` and custom reducers receive the branch's full written value. Normalized String/Symbol keys for `StateGraph::State` and `Data.define` fan-in reduction, and fixed `Context#streaming?` parity in threaded parallel branches under `Runner#call`.
- Internal: decomposed `Runner` into `@api private` `Execution`, `FanOutStep`, `EventEmitter`, and `Frontier` collaborators (no public API changes).

## [0.2.0] - 2026-12-24

### Added
- **Human-in-the-Loop Interrupts & Resume:** Added `StateGraph.interrupt(payload = nil)` and `StateGraph::InterruptSignal < StandardError` (never swallowed by `rescue StateGraph::Error` or `ToolNode`'s default `handle_tool_errors: true`), `RunResult#interrupted?` / `#interrupt_payload`, `TraceStep` `status: :interrupted` observer notifications, `Context#resumed?` / `#resume_value` / `#interrupt_payload`, `Checkpoint#interrupted?` / `#interrupt_payload` (with string-key JSON normalization and `Checkpoint#with` support stored inside existing metadata with zero DB/Redis schema changes), `ToolNode` per-call HITL isolation and completed-call caching across multi-tool batches, and `Runner#resume(thread_id:, input: nil, checkpoint_id: nil, metadata: {}, raise_on_error: true)` with optimistic stale-resume conflict detection and per-step context reset.
- **Checkpointing & Time-Travel History:** Added immutable `StateGraph::Checkpoint` DTO, `Checkpointers::Base` Template Method contract (with 4-method duck-type support), `Checkpointers::MemorySaver` (`Checkpointers::Memory` alias), lazy-loaded `Checkpointers::Postgres` (`pool:` incl. `ActiveRecord::Base.connection_pool`, `connection:`, `url:`, read-only `.schema_sql`, transactional two-statement advisory-lock head CAS with ambient-transaction `SAVEPOINT` support, quoted identifiers, 63-byte index cap, `state::text` JSONB reads, ownership-safe `#close`), lazy-loaded `Checkpointers::Redis` (Cluster-safe hash tags, atomic Lua CAS scripts, optional `ttl:`, `#close`), and host-owned Rails generator `bin/rails generate state_graph:postgres`.
- **Safe OO JSON Serialization:** Added ActiveSupport-compatible `#as_json(options = nil, encoder: nil, **kwargs)`, `#to_json(*args)`, and `.from_h(hash, decoder: nil)` to `State`, `Prompt`, `Message`, `ToolCall`, `Thinking`, and `Usage`, internal `JsonCodec` fallback, and allowlisted `Checkpointers::JsonSerializer` supporting custom `Data.define` structs (reading `members` directly even when `#to_h` is overridden) and `#as_json`/`.from_h` classes.
- **Runner Resume, Fork & History:** Extended `Runner` with optional `checkpointer:`, `#history(thread_id:, limit: nil)`, `thread_id:`/`checkpoint_id:` support on `#call`, optimistic head CAS, and `RunResult#thread_id`/`#checkpoint_id`.
- **Checkpoint Error Taxonomy:** Added `CheckpointError`, `CheckpointNotFoundError`, and `CheckpointConflictError` preserving `#cause`, original backtrace, and completed-step `TraceTelemetry` / `Usage`.

### Changed
- **Runner & Error Internal Organization:** Extracted `# @api private` execution collaborators (`ObserverDispatcher`, `StepExecutor`, `CheckpointSession`) and organized `TraceTelemetry` and error definitions under `lib/state_graph/errors/{execution,adapter,validation,checkpoint}.rb` while keeping public `StateGraph::*` constants and `Runner` APIs backward-compatible.
- **Value-Object Immutability & Appended Members:** Extended `Collection.deep_freeze` to handle `Set`, `Struct`, cyclic references, and `Data.define` subclasses overriding `#to_h`; switched `Time` serialization to non-mutating `.getutc`; and appended optional checkpoint/interrupt members to `Context` and `RunResult` (backward-compatible for keyword calls and keyword pattern matching).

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

[Unreleased]: https://github.com/JakeKaad/state_graph/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/JakeKaad/state_graph/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/JakeKaad/state_graph/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/JakeKaad/state_graph/releases/tag/v0.1.0
