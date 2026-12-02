# PiKit.jl

Unofficial Julia port of the [pi](https://github.com/earendil-works/pi) agent
stack (`pi-ai`, `pi-agent-core`, `pi-coding-agent`). The verified upstream
baseline, capability matrix and known deviations are tracked in
[`upstream-compat.md`](upstream-compat.md).

PiKit is an independent MIT-licensed project. It is not affiliated with the
upstream authors.

## Packages

| Package | Role | Upstream |
|---|---|---|
| [`PiSchema`](schema.md) | zero-dependency JSON Schema compiler: draft 2020-12/7, refs, formats, coerce, strict tools | `pi-schema` |
| [`PiTelemetry`](telemetry.md) | zero-dependency telemetry context, NOOP/in-memory spans, metrics, trace rendering | `pi-telemetry` |
| [`PiAISDK`](sdk.md) | message/content types, event streams, SSE, JSON codec, schema validation, model catalog, credentials, retry, providers | `pi-ai` |
| [`PiAgentCore`](agent-core.md) | agent loop, hooks, queues, abort, tool execution, event model | `pi-agent-core` |
| [`PiDurable`](durable.md) | upstream 1.6.1 core subset: JSONL store, atomic commits, tasks, replay, deferred polling | `pi-durable` |
| [`PiMCP`](mcp.md) | MCP client: JSON-RPC, stdio/Pipe/HTTP transports, tools/resources/prompts, OAuth | `pi-mcp` |
| [`PiCodingAgent`](coding-agent.md) | coding tools, session v3, compaction, system prompt, skills, MCP integration, `AgentSession` runtime | `pi-coding-agent` (library part) |
| [`PiKit`](pikit.md) | CLI (`print`/`json`/`rpc`/`repl`), config, log sink, `PiKit.main` | `pi-coding-agent` (CLI part) |

`PiSchema` and `PiTelemetry` feed `PiAISDK`; `PiAgentCore` builds on it, and
`PiDurable` / `PiMCP` provide sibling runtimes. `PiCodingAgent` combines the
AI, agent, MCP and skills layers, while `PiKit` is the CLI aggregate:

```text
PiSchema ───┐
            ├─→ PiAISDK → PiAgentCore → PiDurable
PiTelemetry ┘                   │
                                ├─→ PiCodingAgent → PiKit
PiMCP ──────────────────────────┘
```

Each package can be installed on its own.

```julia
using Pkg
Pkg.add(["PiSchema", "PiTelemetry", "PiAISDK", "PiAgentCore",
         "PiDurable", "PiMCP", "PiCodingAgent", "PiKit"])
```

From a checkout, `Pkg.develop(path="/path/to/PiKit")` resolves the subpackages
through the root project.

## PiSchema

```julia
using PiSchema
schema = Dict("type" => "object", "required" => ["name"],
              "properties" => Dict("name" => Dict("type" => "string")))
validator = PiSchema.compile(schema)
PiSchema.check(validator, Dict("name" => "PiKit"))   # true
```

See the [PiSchema API reference](schema.md) for drafts, references, formats and
strict tool schemas.

## PiAISDK

```julia
using PiAISDK

PiAISDK.set_responses!([PiAISDK.faux_text("hello")])
model = PiAISDK.find_model("faux/faux-1")
stream = PiAISDK.stream(model, PiAISDK.LLMContext(PiAISDK.AbstractMessage[PiAISDK.UserMessage("hi")]))
message = PiAISDK.result(stream)
message.content[1].text          # "hello"
```

`PiAISDK` installs no global logger: logs use the caller's logger and never
write `~/.pikit` state.

## PiAgentCore

```julia
using PiAISDK, PiAgentCore

PiAISDK.set_responses!([PiAISDK.faux_text("done")])
agent = PiAgentCore.Agent(model=PiAISDK.find_model("faux/faux-1"),
                          tools=PiAgentCore.Tool[], system_prompt="be brief")
PiAgentCore.subscribe(agent, ev -> println(PiAgentCore.event_type(ev)))
PiAgentCore.prompt!(agent, "hello")
```

## PiCodingAgent

```julia
using PiAISDK, PiCodingAgent

cwd = mktempdir()
PiAISDK.set_responses!([PiAISDK.faux_text("done")])
manager = PiCodingAgent.create_session(cwd; dir=cwd, in_memory=true)
session = PiCodingAgent.create_agent_session(
    cwd=cwd, model=PiAISDK.find_model("faux/faux-1"), session_manager=manager,
    settings=Dict{String,Any}("autoCompaction" => false), tools_names=String[])
PiCodingAgent.prompt!(session, "hi")
session.last_assistant.content[1].text   # "done"
PiCodingAgent.close!(session)
```

`grep` uses `ripgrep_jll` and `find` uses `fd_jll`; no binaries are downloaded
at runtime.

## PiDurable

Durable JSONL storage, task/replay semantics and deferred polling live in
[`PiDurable`](durable.md); durable CLI options are documented in
[`cli.md`](cli.md).

## PiMCP

The MCP client and its stdio/Pipe/Streamable HTTP transports, tools, resources,
prompts and OAuth support are documented in [`PiMCP`](mcp.md). Coding-agent
integration uses `mcpServers` settings and exposes MCP tools/resources through
`PiCodingAgent`.

## PiTelemetry

`PiTelemetry` provides explicit telemetry contexts, NOOP and in-memory spans,
metrics and trace rendering; see the [API reference](telemetry.md). Recording is
disabled unless the caller passes a telemetry span through `StreamOptions`.

## PiKit

```sh
julia -m PiKit -p "hi"
julia -m PiKit --mode json -p "hi"
julia -m PiKit --version
```

From a repository checkout, `bin/pikit` is equivalent. See [CLI](cli.md),
[JSON events](json.md) and [Sessions](sessions.md).
