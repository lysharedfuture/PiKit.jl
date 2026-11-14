# The provider file is wired into the module by PiAISDK.jl; including it here
# keeps this test runnable while that registration is being landed.
if !isdefined(AI, :stream_bedrock)
    Base.include(AI, normpath(joinpath(@__DIR__, "..", "..", "src", "providers", "bedrock.jl")))
end

function _bedrock_test_contains_key(value, key)
    if value isa AbstractDict
        haskey(value, key) && return true
        return any(v -> _bedrock_test_contains_key(v, key), values(value))
    elseif value isa AbstractVector
        return any(v -> _bedrock_test_contains_key(v, key), value)
    end
    return false
end

function _bedrock_test_cache_points(value)
    found = Any[]
    if value isa AbstractDict
        haskey(value, "cachePoint") && push!(found, value["cachePoint"])
        for v in values(value)
            append!(found, _bedrock_test_cache_points(v))
        end
    elseif value isa AbstractVector
        for v in value
            append!(found, _bedrock_test_cache_points(v))
        end
    end
    return found
end

@testset "bedrock request mapping" begin
    tool = Dict{String,Any}(
        "name" => "read",
        "description" => "Read a file",
        "parameters" => Dict{String,Any}(
            "type" => "object",
            "properties" => Dict{String,Any}("path" => Dict{String,Any}("type" => "string")),
            "required" => Any["path"]))
    system = AI.SystemMessage("rules"; sections=Pair{String,Union{String,Nothing}}[
        "docs" => "<docs>d</docs>"], tools_added=[tool])
    context = AI.LLMContext(AI.AbstractMessage[
        system,
        AI.UserMessage("hello"),
        AI.AssistantMessage(AI.AbstractContent[
            AI.TextContent("reading"),
            AI.ToolCall("call1", "read", Dict{String,Any}("path" => "a.txt")),
        ]),
        AI.ToolResultMessage("call1", "read", AI.AbstractContent[AI.TextContent("file data")]),
        AI.UserMessage("again"),
    ])
    model = AI.Model("anthropic.claude-test", "Claude Test", "bedrock-converse-stream",
        "amazon-bedrock", "http://127.0.0.1:1";
        max_tokens=256, cost=AI.ModelCost(3.0, 15.0, 0.3, 3.75),
        compat=Dict{String,Any}("region" => "us-east-1", "supportsCache" => true))

    @testset "endpoint resolution" begin
        @test AI.bedrock_endpoint(model) == "http://127.0.0.1:1"
        compat = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", "";
            compat=Dict{String,Any}("bedrockEndpoint" => "https://example.test/bedrock/"))
        @test AI.bedrock_endpoint(compat) == "https://example.test/bedrock/"
        @test AI._bedrock_converse_url("https://example.test/bedrock/", "m") ==
              "https://example.test/bedrock/model/m/converse-stream"

        events = collect(AI.stream_bedrock(
            AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", ""),
            AI.LLMContext(AI.AbstractMessage[AI.SystemMessage("")]),
            AI.StreamOptions(env=Dict{String,String}("AWS_ACCESS_KEY_ID" => "AK",
                                                     "AWS_SECRET_ACCESS_KEY" => "SK"))))
        @test events[end] isa AI.ErrorEvent
        @test occursin("endpoint", lowercase(events[end].error.error_message))
        @test events[end].error.stop_reason == "error"
    end

    @testset "messages, system, tools, inference, and long cache TTL" begin
        opts = AI.StreamOptions(max_tokens=64, temperature=0.2, cache_retention="long")
        body = AI.build_bedrock_body(model, context, opts)

        @test body["inferenceConfig"]["maxTokens"] == 64
        @test body["inferenceConfig"]["temperature"] == 0.2

        @test length(body["system"]) == 2
        @test occursin("rules", body["system"][1]["text"])
        @test occursin("<docs>d</docs>", body["system"][1]["text"])
        @test body["system"][2]["cachePoint"]["type"] == "default"
        @test body["system"][2]["cachePoint"]["ttl"] == "1h"

        messages = body["messages"]
        @test length(messages) == 4
        @test messages[1]["role"] == "user"
        @test messages[1]["content"][1]["text"] == "hello"
        @test messages[2]["role"] == "assistant"
        @test messages[2]["content"][1]["text"] == "reading"
        @test messages[2]["content"][2]["toolUse"]["toolUseId"] == "call1"
        @test messages[2]["content"][2]["toolUse"]["name"] == "read"
        @test messages[2]["content"][2]["toolUse"]["input"]["path"] == "a.txt"
        @test messages[3]["role"] == "user"
        result = messages[3]["content"][1]["toolResult"]
        @test result["toolUseId"] == "call1"
        @test result["status"] == "success"
        @test result["content"][1]["text"] == "file data"
        @test messages[4]["content"][1]["text"] == "again"
        @test messages[4]["content"][end]["cachePoint"]["ttl"] == "1h"

        tools = body["toolConfig"]["tools"]
        @test length(tools) == 2
        spec = tools[1]["toolSpec"]
        @test spec["name"] == "read"
        @test spec["description"] == "Read a file"
        @test spec["inputSchema"]["json"]["properties"]["path"]["type"] == "string"
        @test tools[2]["cachePoint"]["ttl"] == "1h"
        @test body["toolConfig"]["toolChoice"]["auto"] == Dict{String,Any}()

        # The serialized request preserves the same cache point.
        parsed = AI.json_parse(AI.json_write(body))
        @test parsed["system"][2]["cachePoint"]["ttl"] == "1h"
    end

    @testset "short cache uses default cache points without TTL" begin
        body = AI.build_bedrock_body(model, context, AI.StreamOptions(cache_retention="short"))
        points = _bedrock_test_cache_points(body)
        @test length(points) == 3
        @test all(point -> !haskey(point, "ttl"), points)
        @test all(point -> point["type"] == "default", points)
    end

    @testset "no cache points when retention is none or unsupported" begin
        none = AI.build_bedrock_body(model, context, AI.StreamOptions(cache_retention="none"))
        @test !_bedrock_test_contains_key(none, "cachePoint")

        unsupported = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", "";
            compat=Dict{String,Any}("supportsCache" => false))
        no_cache = AI.build_bedrock_body(unsupported, context,
            AI.StreamOptions(cache_retention="long"))
        @test !_bedrock_test_contains_key(no_cache, "cachePoint")
    end

    @testset "tool choice mapping" begin
        any_model = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", "";
            compat=Dict{String,Any}("toolChoice" => :any))
        any_body = AI.build_bedrock_body(any_model, context, AI.StreamOptions())
        @test any_body["toolConfig"]["toolChoice"]["any"] == Dict{String,Any}()

        none_model = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", "";
            compat=Dict{String,Any}("toolChoice" => :none))
        none_body = AI.build_bedrock_body(none_model, context, AI.StreamOptions())
        @test !haskey(none_body, "toolConfig")

        named_model = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", "")
        named_body = AI.build_bedrock_body(named_model, context,
            AI.StreamOptions(identity=Dict{String,Any}("toolChoice" =>
                Dict{String,Any}("type" => "tool", "name" => "read"))))
        @test named_body["toolConfig"]["toolChoice"]["tool"]["name"] == "read"
    end

    @testset "ConverseStream request headers and URL" begin
        mock = start_mock_server(body="",
            headers=Pair{String,String}["content-type" => "application/vnd.amazon.eventstream"])
        try
            request_model = AI.Model("anthropic.claude-test", "Claude Test",
                "bedrock-converse-stream", "amazon-bedrock", "http://127.0.0.1:$(mock.port)";
                max_tokens=128, compat=Dict{String,Any}("region" => "eu-west-2"))
            opts = AI.StreamOptions(max_retries=0,
                env=Dict{String,String}("AWS_ACCESS_KEY_ID" => "AKID",
                                        "AWS_SECRET_ACCESS_KEY" => "SECRET",
                                        "AWS_SESSION_TOKEN" => "TOKEN"))
            events = collect(AI.stream_bedrock(request_model, context, opts))
            @test events[end] isa AI.DoneEvent
            @test events[end].reason == "stop"
            @test length(mock.requests) == 1
            @test mock.requests[1].target ==
                  "/model/anthropic.claude-test/converse-stream"
            headers = Dict(lowercase(String(k)) => String(v)
                           for (k, v) in mock.requests[1].headers)
            @test headers["content-type"] == "application/json"
            @test occursin("AWS4-HMAC-SHA256", headers["authorization"])
            @test occursin("Credential=AKID/", headers["authorization"])
            @test occursin("/eu-west-2/bedrock/aws4_request", headers["authorization"])
            @test haskey(headers, "x-amz-date")
            @test headers["x-amz-security-token"] == "TOKEN"

            sent = request_json(mock)
            @test sent["messages"][1]["content"][1]["text"] == "hello"
            @test sent["inferenceConfig"]["maxTokens"] == 128
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "bearer token and skip-auth headers" begin
        mock = start_mock_server(body="",
            headers=Pair{String,String}["content-type" => "application/vnd.amazon.eventstream"])
        try
            request_model = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock",
                "http://127.0.0.1:$(mock.port)")
            collect(AI.stream_bedrock(request_model, context,
                AI.StreamOptions(max_retries=0,
                    env=Dict{String,String}("AWS_BEARER_TOKEN_BEDROCK" => "BEARER"))))
            token_headers = Dict(lowercase(String(k)) => String(v)
                                 for (k, v) in mock.requests[end].headers)
            @test token_headers["authorization"] == "Bearer BEARER"
            @test !haskey(token_headers, "x-amz-date")

            collect(AI.stream_bedrock(request_model, context,
                AI.StreamOptions(max_retries=0,
                    env=Dict{String,String}("AWS_BEDROCK_SKIP_AUTH" => "1"))))
            skip_headers = Dict(lowercase(String(k)) => String(v)
                                for (k, v) in mock.requests[end].headers)
            @test !haskey(skip_headers, "authorization")
            @test !haskey(skip_headers, "x-amz-date")
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "missing credentials fail before HTTP" begin
        mock = start_mock_server(body="",
            headers=Pair{String,String}["content-type" => "application/vnd.amazon.eventstream"])
        try
            request_model = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock",
                "http://127.0.0.1:$(mock.port)")
            mktempdir() do home
                withenv("HOME" => home, "AWS_PROFILE" => nothing,
                        "AWS_ACCESS_KEY_ID" => nothing, "AWS_SECRET_ACCESS_KEY" => nothing,
                        "AWS_SESSION_TOKEN" => nothing, "AWS_BEARER_TOKEN_BEDROCK" => nothing,
                        "AWS_BEDROCK_SKIP_AUTH" => nothing) do
                    events = collect(AI.stream_bedrock(request_model, context,
                        AI.StreamOptions(max_retries=0)))
                    @test events[end] isa AI.ErrorEvent
                    @test occursin("Missing AWS credentials", events[end].error.error_message)
                    @test isempty(mock.requests)
                end
            end
        finally
            stop_mock_server!(mock)
        end
    end
end
