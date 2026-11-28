# Release 0.2.0 materials

Registration and release notes for the 0.2.0 stack. **Nothing in this page
authorizes a push, tag, PR, Release or Registrator comment**; those actions need
explicit confirmation per `.omp/RULES.md`.

## Preconditions

1. Phase-1 registration `PiKit v0.1.1` is merged and TagBot created its tags.
2. The worktree is clean and each package passes `Pkg.test()`.
3. `scripts/check-project-rules.jl` passes for all eight packages.
4. `scripts/check-registry-parity.jl` passes for versions already in
   `PiKitRegistry`; never register the same version with a different tree.
5. Local registry entries are development-only; General registration uses
   Registrator comments with embedded release notes.

## Versions and order

| Order | Package | Subdir | Version | Depends on |
|---|---|---|---|---|
| 1 | `PiSchema` | `PiSchema` | `0.2.0` | none |
| 2 | `PiTelemetry` | `PiTelemetry` | `0.2.0` | none |
| 3 | `PiAISDK` | `PiAISDK` | `0.2.0` | `PiSchema`, `PiTelemetry` |
| 4 | `PiAgentCore` | `PiAgentCore` | `0.2.0` | `PiAISDK` |
| 5 | `PiDurable` | `PiDurable` | `0.2.0` | `PiAISDK`, `PiAgentCore` |
| 6 | `PiMCP` | `PiMCP` | `0.2.0` | JSON/HTTP/stdlib |
| 7 | `PiCodingAgent` | `PiCodingAgent` | `0.2.0` | `PiAISDK`, `PiAgentCore`, `PiMCP`, GitIgnore |
| 8 | `PiKit` | root | `0.2.0` | all library packages |

`PiSchema`, `PiTelemetry` and `PiMCP` must be registered before `PiAISDK` /
`PiCodingAgent` / `PiKit 0.2.0` because those packages depend on them. Registration order is fixed; each package must be merged before
the next non-independent package.

## Registrator comments

Copy each block into a separate comment on the repository. Do not hand-create
tags or GitHub Releases; TagBot creates both after merge.

### PiAISDK

```text
@JuliaRegistrator register subdir=PiAISDK

Release notes:

## PiAISDK 0.2.0

### Added
- OpenAI Responses and Azure Responses providers, Google Generative AI and
  Vertex, Bedrock ConverseStream, and Mistral conversations adapters.
- OpenRouter image generation, OpenAI Decisions and llama.cpp classifiers.
- `DeferredHandle` and provider deferred capability hooks.
- Prompt-cache retention, session affinity, sampling parameters and raw stream
  observation options.

### Changed
- Provider metadata is keyed by provider id and can share one API adapter.
- Model metadata adds prompt-cache lifetimes, tiered costs, input limits and
  thinking-level maps.
```

### PiAgentCore

```text
@JuliaRegistrator register subdir=PiAgentCore

Release notes:

## PiAgentCore 0.2.0

### Added
- `Tool.replay` and `Tool.output_schema` metadata for durable execution.
- Tool declaration conversion intentionally omits durable-only fields.

### Changed
- Tool constructors default `replay` to `:never`.
```

### PiDurable

```text
@JuliaRegistrator register subdir=PiDurable

Release notes:

## PiDurable 0.2.0

Initial release of the JSONL format-1 durable harness.

### Added
- Atomic commits, torn-line recovery, single-writer store lock and fsync mode.
- Conversations, immutable entries, idempotent submissions, forks and document
  transactions for `pi.agent`, `pi.provider`, `pi.live`, `pi.inbox` and
  `pi.usage`.
- Task checkpoints, restart limits, sleep, resume/close/orphan handling.
- Tool replay policies (`:never`/`:safe`), deferred polling and crash-injection
  hooks.
```

### PiCodingAgent

```text
@JuliaRegistrator register subdir=PiCodingAgent

Release notes:

## PiCodingAgent 0.2.0

### Added
- `custom_message` session entries with fork, projection and context-edit
  support.
- Compaction `details.readFiles`/`modifiedFiles`, `usage`, `fromHook` and a
  hook-provided compaction entry point.

### Changed
- Failed, aborted and length-truncated assistant messages are persisted instead
  of discarded.
- `context_edit(replacement=null)` now removes only its target; related
  toolResult entries require their own explicit edit.
- Overflow/retry recovery appends explicit null edits for the failed assistant
  and its toolResult entries.

### Breaking
- Session context rebuild no longer infers toolResult removal from a removed
  assistant. Consumers relying on the implicit behavior must append explicit
  edits.
```

### PiKit

```text
@JuliaRegistrator register

Release notes:

## PiKit 0.2.0

### Added
- `pikit auth login/status/logout` for Anthropic and OpenAI ChatGPT OAuth.
- `--durable-store`, `--durable-read-only` and `--durable-fsync` durable runtime.
- Four aggregate packages: `PiAISDK`, `PiAgentCore`, `PiCodingAgent`,
  `PiDurable`, while keeping the v0.1 module aliases and CLI entry points.

### Changed
- `PiKit` is the CLI/aggregate layer; `PiCodingAgent` remains library-only.
- API keys and OAuth credentials resolve through the provider store before
  catalog and environment fallbacks.
```

## Post-registration checks

```sh
# wait for each registry PR to merge and TagBot to create tags
julia -e 'using Pkg; Pkg.add(["PiSchema","PiTelemetry","PiAISDK","PiAgentCore","PiDurable","PiMCP","PiCodingAgent","PiKit"]); using PiKit'
```

Record the tag, Release, Documenter deployment and clean-environment install in
`docs/src/upstream-compat.md`; update `ROADMAP.md` open items.
