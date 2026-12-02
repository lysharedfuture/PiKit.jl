# Upstream compatibility

This file is the single source of truth for the upstream `pi` baseline that
PiKit currently targets. `README.md`, `NOTICE`, and the fetch script must not
carry a permanent "pinned" version; update this file instead when a new
upstream revision is verified.

## Current verified baseline

| PiKit | Upstream source | Upstream packages | Verified |
|---|---|---|---|
| 0.3.x (2E sync) | `earendil-works/pi` `1.6.1` snapshot | `pi-ai`, `pi-agent-core`, `pi-coding-agent`, `pi-durable`, `pi-schema`, `pi-mcp`, `pi-telemetry` at 1.6.1 | 2026-12-02 |

The baseline is the verified upstream `1.6.1` snapshot. Package versions are
recorded from their `package.json`; the local snapshot has no Git metadata, so
the 1.6.1 directory is the reproducible source of truth until a commit is
recorded.

## Package layout

Upstream ships one npm package per layer; PiKit mirrors that mapping:

| PiKit package | Upstream package | Notes | Docs |
|---|---|---|---|
| `PiAISDK` | `@earendil-works/pi-ai` | `HTTP`/`JSON` + stdlib only | [sdk.md](sdk.md) |
| `PiAgentCore` | `@earendil-works/pi-agent-core` | depends on `PiAISDK` | [agent-core.md](agent-core.md) |
| `PiCodingAgent` | `@earendil-works/pi-coding-agent` (library part) | tools, session, compaction, runtime | [coding-agent.md](coding-agent.md) |
| `PiDurable` | `@earendil-works/pi-durable` | upstream 1.6.1 **core subset**; signals/parks/gates, tagged 1.6.x API, ConversationTranscript/window/watch, StoreStorage, codemode/images/env/tool-search excluded | [durable.md](durable.md) |
| `PiKit` | `@earendil-works/pi-coding-agent` (CLI/aggregate part) | `print`/`json`/`rpc`/`repl`, config, log sink | [pikit.md](pikit.md) |

Upstream exports CLI parsing from the `pi-coding-agent` package root
(`packages/coding-agent/src/index.ts:3`); PiKit deliberately keeps the library
package free of CLI symbols and puts them in `PiKit` (D6).

## Compatibility matrix

| Area | Status | Evidence |
|---|---|---|
| AI content/message types, JSON codec, `extra` preservation | ported | `PiAISDK/test/ai/json_codec.jl` |
| SSE parsing, event stream, abort polling | ported | `PiAISDK/test/ai/sse.jl`, `PiAISDK/test/ai/event_stream.jl` |
| JSON Schema subset (`validate_arguments`) | ported | `PiAISDK/test/ai/schema.jl` |
| Model catalog, credentials, retry/overflow classification | ported | `PiAISDK/test/ai/models.jl`, `PiAISDK/test/ai/credentials.jl`, `PiAISDK/test/ai/retry.jl` |
| `openai-completions` provider | ported (HTTP SSE) | `PiAISDK/test/ai/openai.jl` |
| `anthropic-messages` provider | ported (HTTP SSE) | `PiAISDK/test/ai/anthropic.jl` |
| `openai-responses` provider | ported (HTTP SSE) | `PiAISDK/test/ai/openai_responses.jl` |
| `azure-openai-responses` provider | ported | `PiAISDK/test/ai/azure_responses.jl` |
| `google-generative-ai` provider | ported (HTTP SSE) | `PiAISDK/test/ai/google_generative.jl` |
| `google-vertex` provider + ADC JWT extension | ported; `OpenSSL` is a weakdep | `PiAISDK/test/ai/google_vertex.jl` |
| `bedrock-converse-stream` | ported: SigV4, CRC-checked event-stream, cache points | `PiAISDK/test/ai/bedrock_sigv4.jl`, `bedrock_stream.jl`, `bedrock_request.jl` |
| `mistral-conversations` | ported: 9-char tool IDs, reasoning gating, bounded errors | `PiAISDK/test/ai/mistral.jl` |
| `openrouter-images` | ported (non-streaming, data URLs) | `PiAISDK/test/ai/images.jl` |
| OpenAI Decisions and llama.cpp classifiers | ported | `PiAISDK/test/ai/classifiers.jl` |
| OAuth login (`anthropic`, `openai`), credential store, `pikit auth` | ported | `PiAISDK/test/ai/credentials_store.jl`, `PiAISDK/test/ai/oauth.jl`, `test/coding/auth_cli.jl` |
| Durable JSONL format-1 store, atomic commits, tasks, replay, deferred polling | ported subset | `PiDurable/test/storage/jsonl.jl`, `PiDurable/test/harness/*` |
| Session failed messages, explicit `context_edit`, `custom_message`, compaction details | ported | `PiCodingAgent/test/coding/custom_message.jl`, `test/coding/compaction.jl` |
| `DeferredHandle` and provider deferred capabilities | ported wire type/capability | `PiAISDK/test/ai/json_codec.jl` |
| `faux` provider | ported | `PiAISDK/test/ai/faux.jl` |
| Agent loop, hooks, parallel tools, queues, abort, listeners | ported | `PiAgentCore/test/agent_core/*` |
| `read/bash/powershell/edit/write/grep/find/ls` | ported (grep via `ripgrep_jll`, find via `fd_jll`) | `PiCodingAgent/test/coding/*` |
| Session v3 read/write/fork, unknown entries, `context_edit: null` | ported | `PiCodingAgent/test/coding/session.jl` |
| Compaction and overflow recovery | ported subset | `PiCodingAgent/test/coding/compaction.jl` |
| print/JSON/RPC/REPL modes | ported | `test/coding/json_rpc.jl`, `test/coding/json_mode.jl` |
| File-first logging with per-file tags | ported | `test/logging.jl`, `test/logging_audit.jl` |
| Package boundaries and snapshot equality | ported | `scripts/check-package-boundaries.jl`, `scripts/snapshot-regression.jl` |

## 2C smoke record

DeepSeek official was executed once on `2026-12-02` with the credential injected
only into the test process. Other providers remain unexecuted; their protocol
coverage is asserted against request/stream snapshots (mock HTTP server, zero
network). A real smoke must be recorded here before release, one row per
provider:

| Provider / model | Stop reason | Usage | Notes |
|---|---|---|---|
| DeepSeek official / `deepseek-chat` | `stop` | input 1190, cacheRead 1024, output 8, total 1198 | HTTP 200; server responded as `deepseek-flash`; `2026-12-02` |
| OpenAI Responses / — | not run | — | needs `OPENAI_API_KEY` |
| Azure Responses / — | not run | — | needs endpoint + key |
| Google Generative AI / — | not run | — | needs `GEMINI_API_KEY` |
| Google Vertex / — | not run | — | needs project/location + ADC |
| Bedrock / — | not run | — | needs AWS credentials |
| Mistral / — | not run | — | needs `MISTRAL_API_KEY` |
| OpenRouter image / — | not run | — | needs `OPENROUTER_API_KEY` |
| Classifier / — | not run | — | needs a Decisions key or local llama-server |

## 2B interoperability

The JSONL fixture in `PiDurable/test/fixtures/format1/` is synthesized from the
upstream format-1 contract, not a copy of an upstream-generated store. Opening
an upstream-produced store with `JsonlStorage` (task 1.3) and opening a PiKit
store with upstream `pi-durable` (task 8.1) remain manual gates and were not
executed in this environment.

## 2D: Schema, MCP, telemetry and skills

| Area | Upstream target | PiKit plan | Status |
|---|---|---|---|
| MCP client | `pi-mcp 1.6.1`: JSON-RPC, stdio/Streamable HTTP/Pipe, tools, resources, client OAuth, no prompts | `PiMCP` from scratch; adds prompts `list/get`; does not depend on `ModelContextProtocol.jl` | ported |
| Skills | Agent Skills `SKILL.md` discovery/validation, ignore, prompt injection, `/skill:name` | `PiCodingAgent` core; `.pi`/agentDir/`.agents`/`--skill`/settings/override/package sources | ported |
| Ignore semantics | npm `ignore 7.0.8`: `.gitignore`/`.ignore`/`.fdignore` | `GitIgnore.jl 0.1.x` for `.gitignore`/`.git/info/exclude`; in-memory adapter for `.ignore`/`.fdignore` | ported, known difference: npm-specific edge cases |

Hard dependencies match upstream package boundaries: `PiAISDK → PiSchema,
PiTelemetry`, `PiAgentCore → PiAISDK`, `PiDurable → PiAISDK, PiAgentCore`,
`PiMCP → JSON/HTTP/stdlib only`, `PiCodingAgent → PiAISDK, PiAgentCore, PiMCP`.

## 2E: Upstream 1.6.1 sync

| Area | Upstream target | PiKit status |
|---|---|---|
| Schema | 1.5.1 builders/coerce/validate and 1.6.1 source | ported: bigint/undefined/unsafe/recursive/equal/validate |
| MCP | `pi-mcp 1.6.1` result/model-content helpers and transport fixes | ported |
| AI | `pi-ai 1.6.1` strict/retry/SSE/catalog, pi-decision, cache-warming helper | ported except Anthropic message threads and Node bundle/session-resource features |
| Agent loop | abort mid-batch results, streamProxy linear parsing | abort ported; streamProxy remains excluded |
| Coding tools | find/grep path semantics, bash full-output errors, edit/read/settings/powershell/session fixes | ported for library tools |
| Durable | `pi-durable 1.6.1` | **core subset only**; see `durable.md` |
| TUI/extensions/codemode | `pi-coding-agent 1.6.1` UI/extension changes | excluded |

Third-party decision: `ModelContextProtocol.jl 0.7.0` is a **server**
implementation (no client API) with a different dependency stack (JSON3,
StructTypes, MacroTools, JWTs, URIs, ...), so PiKit does not depend on it.
`GitIgnore.jl` is dependency-free and git-faithful for `.gitignore`; it is
preferred over per-path `git check-ignore` subprocesses.

## Open items

Unfinished implementation, registration and proof items are tracked in
[`ROADMAP.md`](https://github.com/lysharedfuture/PiKit.jl/blob/main/ROADMAP.md#未完成项--open-items2026-11-15):
2A registration/release (tasks 7.2/7.3), 2C snapshot harness (2.1), live provider
smoke (9.1), and the phase-2 strict gate (9.3), plus the unstarted 2B/2D plans.
The per-provider smoke table above records `not run` until credentials are used.
Third-party design-reference claims were audited on 2026-11-15: the six phase-1
Agentif/LLMTools “borrow” items and the phase-2 `worker_tools.jl` reference are
not implemented (no code, tests or dependencies). See
`PIKIT_JULIA_PORT_PLAN.md` sections “其他一期设计参考” and “二期设计参考”.

## Known deviations

- Failed assistant messages are not persisted; upstream keeps them and filters
  them with `context_edit { replacement: null }`. PiKit applies the exclusion
  when reading upstream sessions.
- `context_edit` non-null replacement is preserved but not interpreted.
- Compaction does not implement split-turn prefix summaries; cut points back up
  to the start of the user turn.
- Deferred responses are recognized but not polled.
- ChatGPT OAuth tokens are stored and sent as Bearer with the JWT
  `chatgpt-account-id` header; the Codex-specific Responses endpoint is out of
  scope for 2C.
- `openai-decisions` rejects OAuth credentials at call time (type check on the
  model or stored credential).
- Full-screen TUI, extensions, skills, themes, MCP, codemode, OAuth login, HTML
  export, image resizing, branch summarization, telemetry,
  `tool.replay`/`output_schema` are out of phase 1.

## Syncing a new upstream revision

1. Fetch a candidate snapshot:

   ```sh
   PI_UPSTREAM_REF=<commit-or-tag> scripts/fetch-upstream.sh
   ```

   Remove `.upstream/` first if it already contains a snapshot.

2. Diff the protocol surfaces:
   - `packages/ai/src/types.ts` and provider adapters
   - `packages/agent/src/agent-loop.ts`, `agent.ts`
   - `packages/coding-agent/src/core/session-manager.ts`
   - upstream `docs/json.md`, `docs/session-format.md`
3. Add or update tests for changed wire shapes; unknown fields must continue to
   round-trip through `extra`.
4. Run the full gate:

   ```sh
   PIKIT_AGENT_DIR=$(mktemp -d) julia --project=. -e 'using Pkg; Pkg.test()'
   julia scripts/check-julia-improvements.jl --phase 1 --strict --upstream .upstream
   ```

5. Update the table above, `docs/src/julia-improvements.md`, and the PiKit version
   if behavior or compatibility changed.
6. Commit, tag, and release PiKit on its own semantic version; do not rewrite
   historical change records that mention older upstream baselines.

## Policy

- PiKit's version is independent of upstream `pi` versions.
- A new upstream revision is "verified" only after the full test gate passes
  and this matrix is updated.
- Protocol additions should be additive: unknown fields go to `extra`, unknown
  session entries remain `UnknownEntry`, and new events must not change the
  meaning of existing ones.
- `README.md` links here instead of claiming a permanent pin.
