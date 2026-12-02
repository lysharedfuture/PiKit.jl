using Documenter
import PiKit
import PiAISDK
import PiAgentCore
import PiCodingAgent
import PiDurable
import PiSchema
import PiTelemetry
import PiMCP

makedocs(
    sitename = "PiKit.jl",
    authors = "PiKit contributors",
    modules = [PiKit, PiAISDK, PiAgentCore, PiCodingAgent, PiDurable, PiSchema, PiTelemetry, PiMCP],
    pages = [
        "Home" => "index.md",
        "CLI" => "cli.md",
        "PiKit (CLI API)" => "pikit.md",
        "PiAISDK" => "sdk.md",
        "PiAgentCore" => "agent-core.md",
        "PiCodingAgent" => "coding-agent.md",
        "PiDurable" => "durable.md",
        "PiSchema" => "schema.md",
        "PiMCP" => "mcp.md",
        "PiTelemetry" => "telemetry.md",
        "JSON events" => "json.md",
        "Sessions" => "sessions.md",
        "Upstream compatibility" => "upstream-compat.md",
        "Release 0.2.0 materials" => "release-0.2.0.md",
        "Release 0.3.0 materials" => "release-0.3.0.md",
        "Julia improvements" => "julia-improvements.md",
    ],
    checkdocs = :exports,
)

if get(ENV, "DOCUMENTER_KEY", "") != ""
    deploydocs(
        repo = "github.com/lysharedfuture/PiKit.jl.git",
        devbranch = "main",
        push_preview = false,
    )
end
