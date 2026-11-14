@testset "stream options" begin
    done = AI.json_write(Dict("choices" => [Dict("delta" => Dict(), "finish_reason" => "stop")],
                              "usage" => Dict("prompt_tokens" => 3, "completion_tokens" => 2,
                                              "total_tokens" => 5)))
    text = AI.json_write(Dict("choices" => [Dict("delta" => Dict("content" => "Hi"))]))
    sse = sse_body([text, done, "[DONE]"])

    # sampling params override named fields; hooks observe the request
    mock = start_mock_server(body=sse)
    try
        model = AI.Model("gpt-test", "GPT", "openai-completions", "openai",
                         "http://127.0.0.1:$(mock.port)"; max_tokens=1024)
        seen = Any[]
        statuses = Int[]
        opts = AI.StreamOptions(api_key="sk-test", max_retries=0, temperature=0.7,
                                session_id="sess-1", cache_retention=:none,
                                sampling_params=Dict{String,Any}("temperature" => 0.1, "top_p" => 0.9),
                                on_response=(status, headers, m) -> push!(statuses, status),
                                on_provider_stream_event=(chunk, m) -> push!(seen, chunk))
        events = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        @test events[end] isa AI.DoneEvent
        @test statuses == [200]
        @test !isempty(seen)
        body = request_json(mock)
        @test body["temperature"] == 0.1
        @test body["top_p"] == 0.9
        @test !haskey(body, "prompt_cache_key")
    finally
        stop_mock_server!(mock)
    end

    # long cache retention maps to the provider field
    mock = start_mock_server(body=sse)
    try
        model = AI.Model("gpt-test", "GPT", "openai-completions", "openai",
                         "http://127.0.0.1:$(mock.port)";
                         compat=Dict{String,Any}("supportsLongCacheRetention" => true))
        opts = AI.StreamOptions(api_key="k", max_retries=0, session_id="sess-2",
                                cache_retention="long")
        collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        body = request_json(mock)
        @test body["prompt_cache_key"] == "sess-2"
        @test body["prompt_cache_retention"] == "24h"
    finally
        stop_mock_server!(mock)
    end

    # on_payload can replace the whole body
    mock = start_mock_server(body=sse)
    try
        model = AI.Model("gpt-test", "GPT", "openai-completions", "openai",
                         "http://127.0.0.1:$(mock.port)")
        opts = AI.StreamOptions(api_key="k", max_retries=0,
                                on_payload=(body, m) -> merge(body, Dict{String,Any}("model" => "swapped")))
        collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        @test request_json(mock)["model"] == "swapped"
    finally
        stop_mock_server!(mock)
    end

    # retry only before the first event, using a scripted non-2xx then 200
    mock = start_mock_server(responses=[
        (status=503, headers=Pair{String,String}["content-type" => "text/plain"], body="busy"),
        (status=200, headers=Pair{String,String}["content-type" => "text/event-stream"], body=sse),
    ])
    try
        model = AI.Model("gpt-test", "GPT", "openai-completions", "openai",
                         "http://127.0.0.1:$(mock.port)")
        opts = AI.StreamOptions(api_key="k", max_retries=1, max_retry_delay_ms=1)
        events = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        @test events[end] isa AI.DoneEvent
        @test length(mock.requests) == 2
    finally
        stop_mock_server!(mock)
    end

    # unknown api yields an error stream, not an exception
    model = AI.Model("m", "m", "no-such-api", "x", "http://x")
    events = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")])))
    @test events[end] isa AI.ErrorEvent
end
