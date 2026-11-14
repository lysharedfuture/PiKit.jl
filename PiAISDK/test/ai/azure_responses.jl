@testset "azure-openai-responses provider" begin
    sse = sse_body([AI.json_write(Dict("type" => "response.completed",
        "response" => Dict("status" => "completed",
                           "usage" => Dict("input_tokens" => 2, "output_tokens" => 1,
                                           "total_tokens" => 3))))])
    mock = start_mock_server(body=sse)
    try
        endpoint = "http://127.0.0.1:$(mock.port)"
        model = AI.Model("deployment-x", "Azure", "azure-openai-responses", "azure", endpoint;
                         compat=Dict{String,Any}("azureApiVersion" => "2025-04-01-preview"))
        out = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
                                AI.StreamOptions(api_key="azure-key", max_retries=0)))
        @test out[end] isa AI.DoneEvent
        target = mock.requests[1].target
        @test occursin("/openai/deployments/deployment-x/responses", target)
        @test occursin("api-version=2025-04-01-preview", target)
        headers = Dict(String(k) => String(v) for (k, v) in mock.requests[1].headers)
        header_names = [lowercase(k) for k in keys(headers)]
        @test "api-key" in header_names
        @test !("authorization" in header_names)
        @test headers["api-key"] == "azure-key"
        req = request_json(mock)
        @test req["store"] === false
        @test req["max_output_tokens"] >= 16
    finally
        stop_mock_server!(mock)
    end

    # missing api-version fails before any HTTP request
    mock = start_mock_server(body=sse)
    try
        model = AI.Model("dep", "Azure", "azure-openai-responses", "azure",
                         "http://127.0.0.1:$(mock.port)")
        out = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
                                AI.StreamOptions(api_key="k", max_retries=0, env=Dict{String,String}())))
        @test out[end] isa AI.ErrorEvent
        @test occursin("api-version", out[end].error.error_message)
        @test isempty(mock.requests)
    finally
        stop_mock_server!(mock)
    end

    # unsupported long-cache field is omitted, request still succeeds
    mock = start_mock_server(body=sse)
    try
        endpoint = "http://127.0.0.1:$(mock.port)"
        model = AI.Model("dep", "Azure", "azure-openai-responses", "azure", endpoint;
                         compat=Dict{String,Any}("azureApiVersion" => "v1",
                                                 "omitPromptCacheRetention" => true))
        opts = AI.StreamOptions(api_key="k", max_retries=0, session_id="s", cache_retention=:long)
        out = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        @test out[end] isa AI.DoneEvent
        req = request_json(mock)
        @test haskey(req, "prompt_cache_key")
        @test !haskey(req, "prompt_cache_retention")
    finally
        stop_mock_server!(mock)
    end
end
