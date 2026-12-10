# Release 0.3.0 materials

Registration and release notes for the `0.3.0` stack. Nothing here authorizes a
push, tag, Release or Registrator comment; those need explicit confirmation.

## Preconditions

1. All eight packages pass `Pkg.test()` on Julia 1.13.4 or newer.
   The minimum is `julia = "1.13.4"`; earlier 1.13 patch releases cannot
   resolve sibling `[sources]` entries from the test sandbox.
2. `scripts/check-project-rules.jl` and
   `scripts/check-package-dependencies.jl --no-upstream` pass.
3. `docs/src/upstream-compat.md` records the verified `1.6.1` snapshot.
4. `PiSchema`, `PiTelemetry` and `PiAISDK` are registered at the new `0.3.0`
   versions; General's old `PiAISDK 0.2.0` tree is not reused.
5. Registration order is fixed; each package is merged before dependent
   packages are triggered.
6. All tags are created by TagBot; never hand-create tags or Releases.

## Versions and order

| Order | Package | Subdir | Version | Depends on |
|---|---|---|---|---|
| 1 | `PiSchema` | `PiSchema` | `0.3.0` | none |
| 2 | `PiTelemetry` | `PiTelemetry` | `0.3.0` | none |
| 3 | `PiMCP` | `PiMCP` | `0.3.0` | JSON/HTTP/stdlib |
| 4 | `PiAISDK` | `PiAISDK` | `0.3.0` | `PiSchema`, `PiTelemetry` |
| 5 | `PiAgentCore` | `PiAgentCore` | `0.3.0` | `PiAISDK` |
| 6 | `PiDurable` | `PiDurable` | `0.3.0` | `PiAISDK`, `PiAgentCore` |
| 7 | `PiCodingAgent` | `PiCodingAgent` | `0.3.0` | `PiAISDK`, `PiAgentCore`, `PiMCP`, GitIgnore |
| 8 | `PiKit` | root | `0.3.0` | all library packages |

`PiMCP` has a name-similarity conflict with the registered `PiMPC`; its General
PR needs the documented maintainer/AutoMerge override. This does not waive the
length, LICENSE, docs or compat checks.

## Upgrade from 0.2.0

- The upstream baseline moves from `1.5.0` to `1.6.1`.
- All eight packages move together to `0.3.0`; use the new versions as a set.
- General's `PiAISDK 0.2.0` tree predates `ConstrainedSampling` and the current
  `PiSchema`/`PiTelemetry` dependencies. Use `PiAISDK 0.3.0`; do not pair the old
  `0.2.0` tree with the current `PiAgentCore`.
- `showCacheMissNotices` is migrated to `notices.cacheMisses`,
  `notices.cacheWarming`, `notices.compactionCosts` and
  `notices.reasoningDrops`; `cacheWarming` now defaults to `"idle"`.
- Provider and model defaults follow the 1.6.1 catalog. Check custom
  `models.json` overrides for retired models.
- `PiDurable 0.3.0` is an upstream **1.6.1 core subset**, not full 1.6.1
  durable. Signals, parks/gates, the tagged 1.6.x reshape,
  `ConversationTranscript`/window/watch, `StoreStorage`, codemode, images, env
  and tool-search remain excluded.

## Registrator comments

Each comment must include its release notes in the same comment.

### PiSchema

```text
@JuliaRegistrator register subdir=PiSchema

Release notes:

## PiSchema 0.3.0
### Added
- `bigint` and `undefined` schema types, coercion and JSON equality.
- `unsafe`, `recursive` and `Validator.validate`.
### Fixed
- Reject NaN and infinities; required `undefined` and relative `$id` references.
```

### PiTelemetry

```text
@JuliaRegistrator register subdir=PiTelemetry

Release notes:

## PiTelemetry 0.3.0
- Subscribe to the upstream 1.6.1 baseline; no public API change.
- Configurable/PiKit stack version alignment.
```

### PiMCP

```text
@JuliaRegistrator register subdir=PiMCP

Release notes:

## PiMCP 0.3.0
### Added
- `create_mcp_result_schema`, `to_mcp_model_content` and `mcp_server_summary`.
### Fixed
- String request-ID echo, linear SSE parsing, bounded JSON/error bodies,
  CR-only events, callback shutdown and stdio cleanup.
```

### PiAISDK

```text
@JuliaRegistrator register subdir=PiAISDK

Release notes:

## PiAISDK 0.3.0
### Added
- `pi-decision` classifier protocol, classifier `responseId`, Google strict
  mode and cache-warming helpers. Anthropic message threads are not included.
### Fixed
- Strict-tool limit fallback, retry/SSE classification, onResponse error
  reporting and 1.6.1 provider/model defaults.
### Breaking
- `ClassifierResult` gains `response_id`; old four-argument construction remains
  compatible.
```

### PiAgentCore

```text
@JuliaRegistrator register subdir=PiAgentCore

Release notes:

## PiAgentCore 0.3.0
### Fixed
- Aborted tool batches now produce an `"Operation aborted"` result for every
  call, including calls that had not started.
```

### PiDurable

```text
@JuliaRegistrator register subdir=PiDurable

Release notes:

## PiDurable 0.3.0
- Upstream `pi-durable 1.6.1` core subset: JSONL format-1 storage, commits,
  documents, tasks/replay, deferred polling and crash recovery.
- Signals, parks/gates, tagged 1.6.x reshape, ConversationTranscript/window/watch,
  StoreStorage, codemode, images, env and tool-search are not included.
```

### PiCodingAgent

```text
@JuliaRegistrator register subdir=PiCodingAgent

Release notes:

## PiCodingAgent 0.3.0
### Fixed
- find/grep path semantics, bash full-output failures and truncation,
  edit diff-before-write, stale read image notes, notices migration,
  PowerShell exit codes and MCP result/model content bridging.
```

### PiKit

```text
@JuliaRegistrator register

Release notes:

## PiKit 0.3.0
- Aggregate/CLI release for the 0.3.0 PiKit stack.
- Updated upstream compatibility, release materials and migration notes.
```
