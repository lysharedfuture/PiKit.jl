@testset "openai-responses provider" begin
    events = [
        Dict("type" => "response.output_item.added", "output_index" => 0,
             "item" => Dict("type" => "message", "id" => "msg_1")),
        Dict("type" => "response.output_text.delta", "output_index" => 0, "delta" => "Hello"),
        Dict("type" => "response.output_item.done", "output_index" => 0,
             "item" => Dict("type" => "message", "id" => "msg_1",
                            "content" => Any[Dict("type" => "output_text", "text" => "Hello")])),
        Dict("type" => "response.output_item.added", "output_index" => 1,
             "item" => Dict("type" => "function_call", "call_id" => "call_1", "name" => "read")),
        Dict("type" => "response.function_call_arguments.delta", "output_index" => 1,
             "delta" => "{\"path\":\"a.txt\"}"),
        Dict("type" => "response.output_item.done", "output_index" => 1,
             "item" => Dict("type" => "function_call", "call_id" => "call_1", "name" => "read",
                            "arguments" => "{\"path\":\"a.txt\"}")),
        Dict("type" => "response.completed",
             "response" => Dict("status" => "completed",
                                "usage" => Dict("input_tokens" => 10, "output_tokens" => 5,
                                                "total_tokens" => 15,
                                                "input_tokens_details" => Dict("cached_tokens" => 4),
                                                "output_tokens_details" => Dict("reasoning_tokens" => 1)))),
    ]
    body = sse_body([AI.json_write(e) for e in events])
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gpt-5", "GPT-5", "openai-responses", "openai",
                         "http://127.0.0.1:$(mock.port)"; max_tokens=1, reasoning=true,
                         cost=AI.ModelCost(1.0, 2.0, 0.5, 0.0),
                         compat=Dict{String,Any}("supportsLongCacheRetention" => true))
        ctx = AI.LLMContext(AI.AbstractMessage[
            AI.SystemMessage("be brief"),
            AI.UserMessage("hello"),
            AI.AssistantMessage(AI.AbstractContent[AI.ToolCall("call_1", "read",
                Dict{String,Any}("path" => "a.txt"))]; stop_reason="toolUse",
                api="openai-responses", provider="openai", model="gpt-5"),
            AI.ToolResultMessage("call_1", "read", AI.AbstractContent[AI.TextContent("data")]),
        ])
        opts = AI.StreamOptions(api_key="sk", max_retries=0, session_id="sess",
                                cache_retention=:long, reasoning="low")
        events_out = collect(AI.stream(model, ctx, opts))
        types = [typeof(e) for e in events_out]
        @test types[1] == AI.StartEvent
        @test AI.TextStartEvent in types
        @test AI.TextDeltaEvent in types
        @test AI.TextEndEvent in types
        @test AI.ToolCallStartEvent in types
        @test AI.ToolCallEndEvent in types
        @test events_out[end] isa AI.DoneEvent
        @test events_out[end].reason == "toolUse"
        msg = events_out[end].message
        @test msg.usage.input == 6
        @test msg.usage.cache_read == 4
        @test msg.usage.output == 5
        @test msg.usage.reasoning == 1

        req = request_json(mock)
        @test req["store"] === false
        @test req["stream"] === true
        @test req["max_output_tokens"] == 16
        @test req["instructions"] == "be brief"
        @test req["prompt_cache_key"] == "sess"
        @test req["prompt_cache_retention"] == "24h"
        @test req["reasoning"]["effort"] == "low"
        kinds = [get(item, "type", "message") for item in req["input"]]
        @test "function_call" in kinds
        @test "function_call_output" in kinds
        fc = [item for item in req["input"] if get(item, "type", "") == "function_call"][1]
        @test fc["call_id"] == "call_1"
        @test fc["name"] == "read"
    finally
        stop_mock_server!(mock)
    end

    # response.failed becomes an error event with the server message
    failed = sse_body([AI.json_write(Dict("type" => "response.failed",
        "response" => Dict("status" => "failed",
                           "error" => Dict("message" => "boom"))))])
    mock = start_mock_server(body=failed)
    try
        model = AI.Model("gpt", "GPT", "openai-responses", "openai", "http://127.0.0.1:$(mock.port)")
        out = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
                                AI.StreamOptions(api_key="k", max_retries=0)))
        @test out[end] isa AI.ErrorEvent
        @test out[end].error.stop_reason == "error"
        @test occursin("boom", out[end].error.error_message)
    finally
        stop_mock_server!(mock)
    end

    # retry only before the first event
    ok_body = sse_body([AI.json_write(Dict("type" => "response.completed",
                    "response" => Dict("status" => "completed", "usage" => Dict{String,Any}())))])
    mock = start_mock_server(responses=[
        (status=503, headers=Pair{String,String}["content-type" => "text/plain"], body="busy"),
        (status=200, headers=Pair{String,String}["content-type" => "text/event-stream"], body=ok_body),
    ])
    try
        model = AI.Model("gpt", "GPT", "openai-responses", "openai", "http://127.0.0.1:$(mock.port)")
        out = collect(AI.stream(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
                                AI.StreamOptions(api_key="k", max_retries=1, max_retry_delay_ms=1)))
        @test out[end] isa AI.DoneEvent
        @test length(mock.requests) == 2
    finally
        stop_mock_server!(mock)
    end
end
