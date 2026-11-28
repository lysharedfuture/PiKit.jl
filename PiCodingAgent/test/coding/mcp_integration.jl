@testset "MCP coding integration" begin
    td = mktempdir()
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    fixture_jl = joinpath(@__DIR__, "..", "fixtures", "mcp_server.jl") |> abspath
    fixture_py = joinpath(@__DIR__, "..", "fixtures", "mcp_server.py") |> abspath
    python = Sys.which("python3")
    command = python === nothing ? julia : python
    args = python === nothing ?
        ["--startup-file=no", "--project=$(abspath(joinpath(@__DIR__, "..", "..", "..", "PiMCP")))", fixture_jl] :
        [fixture_py]
    fixture_timeout = python === nothing ? 120 : 60
    model = AI.Model("faux-1", "faux", "faux", "faux", "http://x"; context_window=128_000)
    settings = Dict{String,Any}(
        "autoCompaction" => false,
        "mcpServers" => Dict{String,Any}(
            "echo" => Dict{String,Any}("command" => command,
                "args" => args,
                "timeout" => fixture_timeout),
            "disabled" => Dict{String,Any}("command" => "/nonexistent", "enabled" => false),
            "bad" => Dict{String,Any}("args" => []),
        ),
    )
    sm = CA.create_session(td; dir=td, in_memory=true)
    s = CA.create_agent_session(cwd=td, model=model, session_manager=sm, settings=settings,
                                tools_names=String[])
    try
        names = Set(t.name for t in s.tools)
        @test "mcp__echo__echo" in names
        @test "list_mcp_resources" in names
        @test "list_mcp_resource_templates" in names
        @test "read_mcp_resource" in names
        @test length(s.mcp_clients) == 1
        @test s.mcp_clients[1].name == "echo"

        echo = only(filter(t -> t.name == "mcp__echo__echo", s.tools))
        result = echo.execute("call-1", Dict("text" => "hi"), nothing, _ -> nothing)
        @test result isa AC.ToolResult
        @test result.content[1].text == "echo: hi"
        @test result.details["mcp"]["content"][1]["text"] == "echo: hi"

        read = only(filter(t -> t.name == "read_mcp_resource", s.tools))
        read_result = read.execute("r", Dict("uri" => "file:///a.txt"), nothing, _ -> nothing)
        @test occursin("resource body", read_result.content[1].text)

        prompt = CA.expand_mcp_prompt(s, "/mcp:prompt echo greet hello")
        @test occursin("<mcp_prompt server=\"echo\" name=\"greet\">", prompt)
        @test occursin("hello prompt", prompt)
        @test_throws ArgumentError CA.expand_mcp_prompt(s, "/mcp:prompt missing greet")

        # OAuth token storage is 0600 and round-trips per server.
        oauth_provider = CA.mcp_oauth_provider(td, "docs", "https://example.com/mcp",
                                               Dict("clientId" => "c"))
        tokens = CA.PiMCP.OAuthTokens("access"; refresh_token="refresh", scope="mcp")
        CA.PiMCP.set_tokens!(oauth_provider.storage, tokens)
        auth_path = joinpath(td, "mcp-auth.json")
        @test isfile(auth_path)
        @test (stat(auth_path).mode & 0o777) == 0o600
        @test CA.PiMCP.get_tokens(oauth_provider.storage).access_token == "access"
        CA.PiMCP.clear_tokens!(oauth_provider.storage)
        @test CA.PiMCP.get_tokens(oauth_provider.storage) === nothing

        s2 = CA.create_agent_session(cwd=td, model=model, session_manager=CA.create_session(td; dir=td, in_memory=true),
                                     settings=Dict{String,Any}("autoCompaction" => false), tools_names=String[])
        @test isempty(s2.mcp_clients)
        @test isempty([t for t in s2.tools if startswith(t.name, "mcp__")])
        CA.close!(s2)
    finally
        CA.close!(s)
    end
end
