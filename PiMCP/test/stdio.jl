using Test

@testset "stdio transport" begin
    pkg = dirname(@__DIR__)
    fixture = joinpath(@__DIR__, "fixtures", "stdio_server.jl")
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    transport = StdioTransport(command=julia,
                               args=["--startup-file=no", "--project=$(pkg)", fixture],
                               cwd=pkg)
    client = McpClient()
    connect!(client, transport)
    @test negotiated_protocol_version(client) == "2025-06-18"
    @test server_info(client)["name"] == "fixture"
    tools = list_tools(client)
    @test length(tools) == 1
    result = call_tool(client, "echo"; arguments=Dict("text" => "hello"))
    @test result["content"][1]["text"] == "echo: hello"
    ping(client)
    close!(client)
    @test connection_state(client) == :closed
    @test transport.closed
end
