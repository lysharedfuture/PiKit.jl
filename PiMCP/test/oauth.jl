using Dates
using Test
using HTTP
using Sockets
using JSON

@testset "oauth discovery and tokens" begin
    port = let s = listen(ip"127.0.0.1", 0); p = getsockname(s)[2]; close(s); p end
    base = "http://127.0.0.1:$(port)"
    token_calls = Ref(0)
    handler = function (req)
        target = req.target
        if req.method == "GET" && occursin("oauth-protected-resource", target)
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("authorization_servers" => [base])))
        elseif req.method == "GET" && occursin("oauth-authorization-server", target)
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("authorization_endpoint" => base * "/authorize",
                    "token_endpoint" => base * "/token",
                    "registration_endpoint" => base * "/register",
                    "scopes_supported" => ["mcp"])))
        elseif req.method == "POST" && occursin("/register", target)
            body = JSON.parse(String(req.body))
            @test body["redirect_uris"][1] == "http://127.0.0.1:7777/callback"
            return HTTP.Response(201, ["Content-Type" => "application/json"],
                JSON.json(Dict("client_id" => "client-1")))
        elseif req.method == "POST" && occursin("/token", target)
            token_calls[] += 1
            body = String(req.body)
            if occursin("grant_type=authorization_code", body)
                @test occursin("code_verifier=", body)
                return HTTP.Response(200, ["Content-Type" => "application/json"],
                    JSON.json(Dict("access_token" => "access-1", "refresh_token" => "refresh-1",
                        "token_type" => "Bearer", "expires_in" => 3600)))
            else
                return HTTP.Response(200, ["Content-Type" => "application/json"],
                    JSON.json(Dict("access_token" => "access-2", "token_type" => "Bearer",
                        "expires_in" => 3600)))
            end
        end
        return HTTP.Response(404)
    end
    server = HTTP.serve!(handler, "127.0.0.1", port; verbose=false)
    try
        sleep(0.2)
        metadata = discover_authorization_server(base)
        @test metadata["token_endpoint"] == base * "/token"

        provider = OAuthClientProvider(server_url=base, redirect_uri="http://127.0.0.1:7777/callback")
        auth = authorization_url(provider; state="state-1", code_verifier="verifier-1")
        @test occursin("client_id=client-1", auth.url)
        @test occursin("code_challenge=", auth.url)
        @test auth.state == "state-1"

        @test_throws OAuthRequiredError complete_authorization!(provider, "code"; state="wrong",
                                                                expected_state="state-1")
        tokens = complete_authorization!(provider, "code"; state="state-1", expected_state="state-1")
        @test tokens.access_token == "access-1"
        @test current_headers(provider)["Authorization"] == "Bearer access-1"

        refreshed = refresh_tokens!(provider)
        @test refreshed.access_token == "access-2"
        @test token_calls[] == 2

        storage = MemoryTokenStorage()
        set_tokens!(storage, OAuthTokens("expired"; refresh_token="r",
                                         expires_at=now(UTC) - Second(5)))
        provider2 = OAuthClientProvider(server_url=base, redirect_uri="http://127.0.0.1:7777/callback",
                                        storage=storage)
        provider2.client_id = "client-1"
        @test current_headers(provider2)["Authorization"] == "Bearer access-2"
    finally
        close(server)
    end
end

@testset "oauth loopback callback" begin
    port = let s = listen(ip"127.0.0.1", 0); p = getsockname(s)[2]; close(s); p end
    cbport = let s = listen(ip"127.0.0.1", 0); p = getsockname(s)[2]; close(s); p end
    base = "http://127.0.0.1:$(port)"
    token_calls = Ref(0)
    handler = function (req)
        target = req.target
        if req.method == "GET" && occursin("oauth-protected-resource", target)
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("authorization_servers" => [base])))
        elseif req.method == "GET" && occursin("oauth-authorization-server", target)
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("authorization_endpoint" => base * "/authorize",
                    "token_endpoint" => base * "/token",
                    "registration_endpoint" => base * "/register")))
        elseif req.method == "POST" && occursin("/register", target)
            return HTTP.Response(201, ["Content-Type" => "application/json"],
                JSON.json(Dict("client_id" => "client-loopback")))
        elseif req.method == "POST" && occursin("/token", target)
            token_calls[] += 1
            body = String(req.body)
            @test occursin("code=code-1", body)
            @test occursin("state", body) == false
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("access_token" => "access-loopback", "refresh_token" => "refresh-loopback",
                    "token_type" => "Bearer", "expires_in" => 3600)))
        end
        return HTTP.Response(404)
    end
    server = HTTP.serve!(handler, "127.0.0.1", port; verbose=false)
    try
        sleep(0.2)
        provider = OAuthClientProvider(server_url=base,
            redirect_uri="http://127.0.0.1:$(cbport)/callback")
        auth = authorization_url(provider; state="state-loopback", code_verifier="verifier-loopback")
        callback_task = @async begin
            sleep(0.2)
            try
                HTTP.get("http://127.0.0.1:$(cbport)/callback?code=code-1&state=state-loopback")
            catch err
                @debug "callback request ended" exception=(err, catch_backtrace())
            end
        end
        callback = wait_for_callback(cbport; expected_state="state-loopback", timeout=5)
        @test callback.code == "code-1"
        tokens = complete_authorization!(provider, callback.code; state=callback.state,
                                          expected_state="state-loopback")
        @test tokens.access_token == "access-loopback"
        @test token_calls[] == 1
        wait(callback_task)
    finally
        close(server)
    end
end

@testset "OAuth 401 refresh and retry once" begin
    port = let s = listen(ip"127.0.0.1", 0); p = getsockname(s)[2]; close(s); p end
    base = "http://127.0.0.1:$(port)"
    token_calls = Ref(0)
    post_auth = String[]
    handler = function (req)
        if req.method == "POST" && occursin("/token", req.target)
            token_calls[] += 1
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("access_token" => "access-2", "refresh_token" => "refresh-2",
                    "token_type" => "Bearer", "expires_in" => 3600)))
        elseif req.method == "POST" && occursin("/mcp", req.target)
            auth = HTTP.header(req, "Authorization")
            push!(post_auth, auth)
            if auth != "Bearer access-2"
                return HTTP.Response(401, "unauthorized")
            end
            body = JSON.parse(String(req.body))
            haskey(body, "id") || return HTTP.Response(202)
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("jsonrpc" => "2.0", "id" => body["id"],
                    "result" => Dict("protocolVersion" => "2025-11-25",
                        "capabilities" => Dict(), "serverInfo" => Dict("name" => "oauth-mcp",
                                                                        "version" => "1")))))
        end
        return HTTP.Response(404)
    end
    server = HTTP.serve!(handler, "127.0.0.1", port; verbose=false)
    try
        sleep(0.2)
        storage = MemoryTokenStorage(OAuthTokens("access-1"; refresh_token="refresh-1"))
        provider = OAuthClientProvider(server_url=base,
            redirect_uri="http://127.0.0.1:7777/callback", client_id="client-1",
            storage=storage)
        provider.metadata = Dict{String,Any}(
            "authorization_endpoint" => base * "/authorize",
            "token_endpoint" => base * "/token")
        transport = StreamableHttpTransport(url=base * "/mcp", auth_provider=provider,
                                            get_stream=false)
        client = McpClient()
        connect!(client, transport)
        @test server_info(client)["name"] == "oauth-mcp"
        @test token_calls[] == 1
        @test length(post_auth) >= 2
        @test post_auth[1] == "Bearer access-1"
        @test post_auth[2] == "Bearer access-2"
        close!(client)
    finally
        close(server)
    end
end
