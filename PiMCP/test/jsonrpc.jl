using Test

include("helpers.jl")

function init_result(version=LATEST_PROTOCOL_VERSION)
    return Dict{String,Any}(
        "protocolVersion" => version,
        "capabilities" => Dict{String,Any}("tools" => Dict{String,Any}()),
        "serverInfo" => Dict{String,Any}("name" => "mock", "version" => "1.0.0"),
    )
end

@testset "jsonrpc and client" begin
    received_methods = String[]
    transport = ScriptedTransport() do t, message
        method = String(message["method"])
        push!(received_methods, method)
        if method == "initialize"
            reply(t, message["id"], init_result("2024-11-05"))
        elseif method == "tools/list"
            cursor = get(get(message, "params", Dict()), "cursor", nothing)
            if cursor === nothing
                reply(t, message["id"], Dict("tools" => [Dict("name" => "a",
                      "inputSchema" => Dict("type" => "object"))], "nextCursor" => "p2"))
            else
                reply(t, message["id"], Dict("tools" => [Dict("name" => "b",
                      "inputSchema" => Dict("type" => "object"))]))
            end
        elseif method == "tools/call"
            reply(t, message["id"], Dict("content" => [Dict("type" => "text", "text" => "failed")],
                                         "isError" => true))
        elseif method == "resources/read"
            reply(t, message["id"], Dict("contents" => [Dict("uri" => "file:///a", "text" => "hi")]))
        elseif method == "slow"
            # no response
        elseif method == "progress"
            token = get(get(message, "params", Dict()), "_meta", Dict())["progressToken"]
            PiMCP.emit_message!(t, PiMCP.rpc_notification("notifications/progress",
                Dict("progressToken" => token, "progress" => 0.5, "message" => "half")))
            reply(t, message["id"], Dict("ok" => true))
        end
    end

    client = McpClient()
    result = connect!(client, transport)
    @test result["protocolVersion"] == "2024-11-05"
    @test connection_state(client) == :connected
    @test negotiated_protocol_version(client) == "2024-11-05"
    @test received_methods[1:2] == ["initialize", "notifications/initialized"]

    tools = list_tools(client)
    @test [t["name"] for t in tools] == ["a", "b"]

    called = call_tool(client, "a"; arguments=Dict("x" => 1))
    @test called["isError"] === true

    read = read_resource(client, "file:///a")
    @test read["contents"][1]["text"] == "hi"

    # Unknown notifications are ignored and keep the connection usable.
    PiMCP.emit_message!(transport, PiMCP.rpc_notification("notifications/unknown",
                                                          Dict("x" => 1)))
    @test connection_state(client) == :connected

    progress = Any[]
    @test request(client, "progress", Dict("x" => 1),
                  McpRequestOptions(on_progress=p -> push!(progress, p)))["ok"] === true
    @test progress[1]["progress"] == 0.5

    @test_throws McpTimeoutError request(client, "slow", nothing, McpRequestOptions(timeout_ms=40))
    @test connection_state(client) == :connected

    close!(client)
    @test connection_state(client) == :closed
    @test transport.closed

    named = McpClient(McpClientOptions(name="custom", version="9.9.9"))
    named_transport = ScriptedTransport() do t, message
        if message["method"] == "initialize"
            @test message["params"]["clientInfo"]["name"] == "custom"
            @test message["params"]["clientInfo"]["version"] == "9.9.9"
            reply(t, message["id"], init_result())
        end
    end
    connect!(named, named_transport)
    close!(named)
end

@testset "client validation" begin
    transport = ScriptedTransport() do t, message
        if message["method"] == "initialize"
            reply(t, message["id"], Dict("protocolVersion" => "9999-01-01",
                                         "capabilities" => Dict(),
                                         "serverInfo" => Dict("name" => "x", "version" => "1")))
        end
    end
    client = McpClient()
    @test_throws ErrorException connect!(client, transport)
    @test connection_state(client) == :closed
end
