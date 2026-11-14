@testset "PKCE and authorize URL" begin
    verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    @test AI.oauth_challenge(verifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
    v, c = AI.oauth_pkce()
    @test 43 <= length(v) <= 128
    @test AI.oauth_challenge(v) == c
    url = AI.oauth_authorize_url("anthropic"; state="st", challenge="ch")
    @test startswith(url, "https://claude.ai/oauth/authorize?")
    @test occursin("code_challenge_method=S256", url)
    @test occursin("state=st", url)
end

@testset "OAuth input parsing" begin
    @test AI.oauth_parse_input("abc#st") == ("abc", "st", nothing)
    @test AI.oauth_parse_input("code=abc&state=st") == ("abc", "st", nothing)
    @test AI.oauth_parse_input("http://127.0.0.1:1455/auth/callback?code=x&state=y&client_id=z") ==
          ("x", "y", "z")
    @test AI.oauth_parse_input("abc") == ("abc", nothing, nothing)
    @test AI.oauth_parse_input("") == (nothing, nothing, nothing)
end

@testset "OAuth token exchange and refresh" begin
    anthropic = AI.oauth_provider("anthropic")
    mock = start_mock_server(responses=[
        (body=AI.json_write(Dict("access_token" => "acc", "refresh_token" => "ref",
                                  "expires_in" => 3600)),),
        (body=AI.json_write(Dict("access_token" => "acc2", "expires_in" => 60)),),
    ], headers=["content-type" => "application/json"])
    spec = AI.OAuthProviderSpec(anthropic.id, anthropic.authorize_url,
        "http://127.0.0.1:$(mock.port)/token", anthropic.client_id, anthropic.scopes,
        anthropic.callback_host, anthropic.callback_port, anthropic.callback_path,
        anthropic.redirect_uri, anthropic.copy_code_redirect_uri, :json)
    AI.OAUTH_PROVIDERS["test-anthropic"] = spec
    try
        entry = AI.oauth_exchange("test-anthropic", "code", "verifier")
        @test entry["type"] == "oauth"
        @test entry["access"] == "acc"
        @test entry["refresh"] == "ref"
        @test entry["expires"] > AI.time_millis()
        req = request_json(mock, 1)
        @test req["grant_type"] == "authorization_code"
        @test req["code_verifier"] == "verifier"
        refreshed = AI.oauth_refresh("test-anthropic", "ref")
        @test refreshed["access"] == "acc2"
        @test refreshed["refresh"] == "ref"
        @test request_json(mock, 2)["grant_type"] == "refresh_token"
    finally
        delete!(AI.OAUTH_PROVIDERS, "test-anthropic")
        stop_mock_server!(mock)
    end
end

@testset "OAuth token exchange form encoding" begin
    openai = AI.oauth_provider("openai")
    mock = start_mock_server(body=AI.json_write(Dict("access_token" => "acc", "expires_in" => 60)))
    spec = AI.OAuthProviderSpec(openai.id, openai.authorize_url,
        "http://127.0.0.1:$(mock.port)/token", openai.client_id, openai.scopes,
        openai.callback_host, openai.callback_port, openai.callback_path,
        openai.redirect_uri, openai.copy_code_redirect_uri, :form)
    AI.OAUTH_PROVIDERS["test-openai"] = spec
    try
        entry = AI.oauth_exchange("test-openai", "code", "verifier"; state="st", client_id="cid")
        @test entry["access"] == "acc"
        body = mock.requests[1].payload
        @test occursin("grant_type=authorization_code", body)
        @test occursin("client_id=cid", body)
        @test occursin("state=st", body)
    finally
        delete!(AI.OAUTH_PROVIDERS, "test-openai")
        stop_mock_server!(mock)
    end
end

@testset "OAuth refresh once under lock" begin
    dir = mktempdir()
    agent_dir = joinpath(dir, "agent")
    AI.auth_write!("refresh-test", Dict{String,Any}("type" => "oauth", "access" => "old",
        "refresh" => "ref", "expires" => 1, "client_id" => "cid"); agent_dir=agent_dir)
    anthropic = AI.oauth_provider("anthropic")
    mock = start_mock_server(body=AI.json_write(Dict("access_token" => "new", "expires_in" => 3600)))
    spec = AI.OAuthProviderSpec(anthropic.id, anthropic.authorize_url,
        "http://127.0.0.1:$(mock.port)/token", anthropic.client_id, anthropic.scopes,
        anthropic.callback_host, anthropic.callback_port, anthropic.callback_path,
        anthropic.redirect_uri, anthropic.copy_code_redirect_uri, :json)
    AI.OAUTH_PROVIDERS["refresh-test"] = spec
    try
        @test AI.oauth_access_token("refresh-test"; agent_dir=agent_dir) == "new"
        @test AI.oauth_access_token("refresh-test"; agent_dir=agent_dir) == "new"
        @test length(mock.requests) == 1
        stored = AI.auth_get("refresh-test"; agent_dir=agent_dir)
        @test stored["access"] == "new"
        @test stored["expires"] > AI.time_millis()
    finally
        delete!(AI.OAUTH_PROVIDERS, "refresh-test")
        stop_mock_server!(mock)
    end
end

@testset "OAuth refresh failure keeps credential" begin
    dir = mktempdir()
    agent_dir = joinpath(dir, "agent")
    AI.auth_write!("refresh-fail", Dict{String,Any}("type" => "oauth", "access" => "old",
        "refresh" => "ref", "expires" => 1, "client_id" => "cid"); agent_dir=agent_dir)
    anthropic = AI.oauth_provider("anthropic")
    mock = start_mock_server(status=500, body="boom")
    spec = AI.OAuthProviderSpec(anthropic.id, anthropic.authorize_url,
        "http://127.0.0.1:$(mock.port)/token", anthropic.client_id, anthropic.scopes,
        anthropic.callback_host, anthropic.callback_port, anthropic.callback_path,
        anthropic.redirect_uri, anthropic.copy_code_redirect_uri, :json)
    AI.OAUTH_PROVIDERS["refresh-fail"] = spec
    try
        @test_throws ErrorException AI.oauth_access_token("refresh-fail"; agent_dir=agent_dir)
        stored = AI.auth_get("refresh-fail"; agent_dir=agent_dir)
        @test stored["access"] == "old"
        @test stored["refresh"] == "ref"
    finally
        delete!(AI.OAUTH_PROVIDERS, "refresh-fail")
        stop_mock_server!(mock)
    end
end

@testset "OAuth headers" begin
    mock = start_mock_server(status=401, body="nope")
    try
        model = AI.Model("claude", "Claude", "anthropic-messages", "oauth-test",
                         "http://127.0.0.1:$(mock.port)"; reasoning=true)
        ctx = AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")])
        collect(AI.stream(model, ctx, AI.StreamOptions(api_key="tok", auth_type="oauth", max_retries=0)))
        headers = Dict(lowercase(string(k)) => string(v) for (k, v) in mock.requests[1].headers)
        @test headers["authorization"] == "Bearer tok"
        @test !haskey(headers, "x-api-key")
        @test occursin("oauth-2025-04-20", headers["anthropic-beta"])

        payload = AI.Base64.base64encode(codeunits(AI.json_write(Dict("chatgpt_account_id" => "acct"))))
        payload = replace(String(payload), '+' => '-', '/' => '_', '=' => "")
        jwt = "e30.$(payload).sig"
        model2 = AI.Model("gpt", "GPT", "openai-responses", "oauth-test",
                          "http://127.0.0.1:$(mock.port)")
        collect(AI.stream(model2, ctx, AI.StreamOptions(api_key=jwt, auth_type="oauth", max_retries=0)))
        headers2 = Dict(lowercase(string(k)) => string(v) for (k, v) in mock.requests[2].headers)
        @test headers2["authorization"] == "Bearer $jwt"
        @test headers2["chatgpt-account-id"] == "acct"
        @test headers2["originator"] == "pikit"
    finally
        stop_mock_server!(mock)
    end
end
