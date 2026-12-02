# PiCodingAgent

`PiCodingAgent` is the coding-agent library layer of PiKit: file and shell
tools, session v3 JSONL format, compaction, skills, MCP integration,
system-prompt builder, and `AgentSession` runtime. It builds on `PiAISDK` and
`PiAgentCore`, uses `PiMCP` for MCP servers, and sits below the `PiKit` CLI.

A minimal session:

```julia
using PiAISDK, PiCodingAgent

cwd = mktempdir()
PiAISDK.set_responses!([PiAISDK.faux_text("done")])

manager = create_session(cwd; dir=cwd, in_memory=true)
session = create_agent_session(
    cwd=cwd,
    model=PiAISDK.find_model("faux/faux-1"),
    session_manager=manager,
    settings=Dict{String,Any}("autoCompaction" => false),
    tools_names=String[],
)
prompt!(session, "hi")
close!(session)
```

Tools are created with [`create_tools`](@ref PiCodingAgent.create_tools) (or [`create_tool`](@ref PiCodingAgent.create_tool));
`grep` is backed by `ripgrep_jll` and `find` by `fd_jll`, so no binaries are
downloaded at runtime. Sessions are JSONL files managed by
[`create_session`](@ref PiCodingAgent.create_session), [`load_session`](@ref PiCodingAgent.load_session), [`fork_session`](@ref PiCodingAgent.fork_session), and
[`build_context`](@ref PiCodingAgent.build_context); [`compact!`](@ref PiCodingAgent.compact!) summarizes older context when the
window fills up. Settings include `notices.*` for transcript notices and
`cacheWarming` (`"idle"` by default); `read` reports unsupported images through
`details.imageUnsupportedByModel` rather than persisting a model-specific warning.

## API reference

```@autodocs
Modules = [PiCodingAgent]
```
