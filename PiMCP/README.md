# PiMCP

Upstream baseline: `pi-mcp 1.6.1`; package version `0.3.0`.

Independent Model Context Protocol client for Julia: JSON-RPC 2.0, stdio,
Pipe and Streamable HTTP transports, tools/resources/prompts, content
conversion, output limits, naming/config helpers, and client OAuth.

## Position

```
PiSchema ← PiAISDK ← PiAgentCore ← PiDurable ← PiMCP ← PiCodingAgent ← PiKit
```

`PiMCP` does not depend on `PiAISDK`. `PiCodingAgent` depends on it directly and
bridges MCP tools into its tool registry.

## Upstream mapping

Ports `packages/mcp` (`@earendil-works/pi-mcp`, MCP `2025-11-25`, compatible
with `2025-06-18`/`2025-03-26`/`2024-11-05`). Prompts `list/get` extend the
upstream client, which did not expose them.

## Install

```julia
using Pkg
Pkg.develop(path="PiMCP")
```

## Example

```julia
using PiMCP

client = McpClient()
connect!(client, StdioTransport(command="my-mcp-server"))
try
    for tool in list_tools(client)
        println(tool["name"])
    end
    result = call_tool(client, "echo"; arguments=Dict("text" => "hi"))
    println(to_llm_content(result))
finally
    close!(client)
end
```

## Documentation

<https://lysharedfuture.github.io/PiKit.jl/dev/mcp/>

## License

MIT. See `LICENSE`.
