@testset "auth store" begin
    dir = mktempdir()
    agent_dir = joinpath(dir, "agent")
    AI.auth_write!("anthropic", Dict{String,Any}("type" => "oauth", "access" => "a",
        "refresh" => "r", "expires" => 1, "client_id" => "c"); agent_dir=agent_dir)
    path = joinpath(agent_dir, "auth.json")
    @test isfile(path)
    if !Sys.iswindows()
        @test (stat(path).mode & 0o777) == 0o600
    end
    entries = AI.auth_entries(; agent_dir=agent_dir)
    @test entries["anthropic"]["access"] == "a"
    status = AI.auth_status(; agent_dir=agent_dir, now_ms=10)
    @test status["anthropic"]["type"] == "oauth"
    @test status["anthropic"]["expired"] == true
    @test !haskey(status["anthropic"], "access")
    @test AI.auth_delete!("anthropic"; agent_dir=agent_dir)
    @test !isfile(path)
    @test !AI.auth_delete!("anthropic"; agent_dir=agent_dir)
end

@testset "auth store reads v0.1 location" begin
    dir = mktempdir()
    agent_dir = joinpath(dir, "agent")
    mkpath(agent_dir)
    open(joinpath(dir, "auth.json"), "w") do io
        write(io, AI.json_write(Dict("openai" => Dict("type" => "api_key", "key" => "legacy"))))
    end
    @test AI.auth_get("openai"; agent_dir=agent_dir)["key"] == "legacy"
end


@testset "concurrent expired tokens refresh once" begin
    dir = mktempdir()
    agent_dir = joinpath(dir, "agent")
    AI.auth_write!("refresh-race", Dict{String,Any}("type" => "oauth", "access" => "old",
        "refresh" => "ref", "expires" => 1, "client_id" => "cid"); agent_dir=agent_dir)
    anthropic = AI.oauth_provider("anthropic")
    mock = start_mock_server(body=AI.json_write(Dict("access_token" => "new", "expires_in" => 3600)))
    spec = AI.OAuthProviderSpec(anthropic.id, anthropic.authorize_url,
        "http://127.0.0.1:$(mock.port)/token", anthropic.client_id, anthropic.scopes,
        anthropic.callback_host, anthropic.callback_port, anthropic.callback_path,
        anthropic.redirect_uri, anthropic.copy_code_redirect_uri, :json)
    AI.OAUTH_PROVIDERS["refresh-race"] = spec
    try
        tokens = Vector{String}(undef, 2)
        @sync begin
            for i in 1:2
                @async (tokens[i] = AI.oauth_access_token("refresh-race"; agent_dir=agent_dir))
            end
        end
        @test tokens == ["new", "new"]
        @test length(mock.requests) == 1
    finally
        delete!(AI.OAUTH_PROVIDERS, "refresh-race")
        stop_mock_server!(mock)
    end
end
