using Test

# The adapter is included here until the package entry point registers it, so
# this harness works both standalone and from `runtests.jl`.
const MISTRAL_PROVIDER_FILE = normpath(joinpath(@__DIR__, "..", "..", "src", "providers", "mistral.jl"))
isdefined(AI, :stream_mistral) || @eval AI include($MISTRAL_PROVIDER_FILE)
AI.register_provider!("mistral-conversations", AI.stream_mistral)

function mistral_test_model(mock; reasoning=false, compat=Dict{String,Any}(),
                            thinking_level_map=Dict{String,Union{String,Nothing}}(), input=["text"])
    return AI.Model("mistral-small-latest", "Mistral Small", "mistral-conversations", "mistral",
                    "http://127.0.0.1:$(mock.port)"; reasoning=reasoning, compat=compat,
                    thinking_level_map=thinking_level_map, input=input, max_tokens=1024,
                    cost=AI.ModelCost(0.1, 0.3, 0.05, 0.0))
end

function mistral_test_opts(; kwargs...)
    return AI.StreamOptions(; api_key="test-key", max_retries=0, timeout_ms=5000, kwargs...)
end

function mistral_request_header(mock, index, name)
    for (k, v) in mock.requests[index].headers
        lowercase(k) == name && return v
    end
    return nothing
end

function mistral_chunk(delta; finish_reason=nothing, usage=nothing, id=nothing)
    chunk = Dict{String,Any}(
        "choices" => Any[Dict{String,Any}("delta" => delta, "finish_reason" => finish_reason)])
    id === nothing || (chunk["id"] = id)
    usage === nothing || (chunk["usage"] = usage)
    return AI.json_write(chunk)
end

mistral_done() = "[DONE]"

@testset "mistral-conversations provider" begin
    @testset "request dialect and named tool choice" begin
        sse = sse_body([
            mistral_chunk(Dict{String,Any}("content" => "Hi"); id="resp_1"),
            mistral_chunk(Dict{String,Any}(),
                finish_reason="stop",
                usage=Dict{String,Any}("prompt_tokens" => 12, "completion_tokens" => 3,
                                       "total_tokens" => 15)),
            mistral_done(),
        ])
        mock = start_mock_server(body=sse)
        try
            model = mistral_test_model(mock; compat=Dict{String,Any}(
                "toolChoice" => Dict{String,Any}(
                    "type" => "function",
                    "function" => Dict{String,Any}("name" => "get_weather"))))
            tool = Dict{String,Any}("name" => "get_weather", "description" => "Weather lookup",
                                    "parameters" => Dict{String,Any}("type" => "object"))
            long_id = "abcdefghijklmnopqrst"
            ctx = AI.LLMContext(AI.AbstractMessage[
                AI.SystemMessage("rules", tools_added=[tool]),
                AI.UserMessage("hello"),
                AI.AssistantMessage(AI.AbstractContent[
                    AI.TextContent("checking"),
                    AI.ToolCall(long_id, "get_weather", Dict{String,Any}("city" => "Paris")),
                ]),
                AI.ToolResultMessage(long_id, "get_weather", "sunny"),
            ])
            events = collect(AI.stream(model, ctx, mistral_test_opts()))
            @test events[1] isa AI.StartEvent
            @test events[end] isa AI.DoneEvent
            @test events[end].reason == "stop"
            @test events[end].message.response_id == "resp_1"

            request = mock.requests[1]
            @test request.target == "/v1/chat/completions"
            @test mistral_request_header(mock, 1, "authorization") == "Bearer test-key"
            @test mistral_request_header(mock, 1, "content-type") == "application/json"
            body = AI.json_parse(request.payload)
            @test body["model"] == "mistral-small-latest"
            @test body["stream"] === true
            @test body["max_tokens"] == 1024

            messages = body["messages"]
            @test messages[1]["role"] == "system"
            @test messages[1]["content"] == "rules"
            @test messages[2] == Dict{String,Any}("role" => "user", "content" => "hello")
            @test messages[3]["role"] == "assistant"
            @test messages[3]["content"] == Any[Dict{String,Any}("type" => "text", "text" => "checking")]
            call = messages[3]["tool_calls"][1]
            @test call["type"] == "function"
            @test call["function"]["name"] == "get_weather"
            @test AI.json_parse(call["function"]["arguments"])["city"] == "Paris"
            @test length(call["id"]) == 9
            @test messages[4]["role"] == "tool"
            @test messages[4]["tool_call_id"] == call["id"]

            @test body["tools"][1]["type"] == "function"
            @test body["tools"][1]["function"]["name"] == "get_weather"
            @test body["tools"][1]["function"]["parameters"] == Dict{String,Any}("type" => "object")
            @test body["tool_choice"] == Dict{String,Any}(
                "type" => "function", "function" => Dict{String,Any}("name" => "get_weather"))

            choices = ("auto", "none", "any", "required")
            for (i, choice) in enumerate(choices)
                variant = mistral_test_model(mock; compat=Dict{String,Any}("toolChoice" => choice))
                collect(AI.stream(variant, ctx, mistral_test_opts()))
                variant_body = AI.json_parse(mock.requests[1 + i].payload)
                @test variant_body["tool_choice"] == choice
            end
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "unsupported reasoning fields omitted" begin
        sse = sse_body([mistral_chunk(Dict{String,Any}(), finish_reason="stop"), mistral_done()])
        mock = start_mock_server(body=sse)
        try
            ctx = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""), AI.UserMessage("hi")])

            plain_model = mistral_test_model(mock; reasoning=false,
                compat=Dict{String,Any}("supportsReasoning" => false))
            collect(AI.stream(plain_model, ctx, mistral_test_opts(reasoning="high")))
            body = AI.json_parse(mock.requests[1].payload)
            @test !haskey(body, "prompt_mode")
            @test !haskey(body, "reasoning_effort")

            prompt_model = mistral_test_model(mock; reasoning=true)
            collect(AI.stream(prompt_model, ctx, mistral_test_opts(reasoning="medium")))
            body = AI.json_parse(mock.requests[2].payload)
            @test body["prompt_mode"] == "reasoning"
            @test !haskey(body, "reasoning_effort")

            effort_model = mistral_test_model(mock; reasoning=true,
                thinking_level_map=Dict{String,Union{String,Nothing}}("high" => "high"))
            collect(AI.stream(effort_model, ctx, mistral_test_opts(reasoning="high")))
            body = AI.json_parse(mock.requests[3].payload)
            @test body["reasoning_effort"] == "high"
            @test !haskey(body, "prompt_mode")

            off_model = mistral_test_model(mock; reasoning=true)
            collect(AI.stream(off_model, ctx, mistral_test_opts(reasoning="off")))
            body = AI.json_parse(mock.requests[4].payload)
            @test !haskey(body, "prompt_mode")
            @test !haskey(body, "reasoning_effort")

            gated_model = mistral_test_model(mock; reasoning=true,
                compat=Dict{String,Any}("supportsReasoning" => false))
            collect(AI.stream(gated_model, ctx, mistral_test_opts(reasoning="high")))
            body = AI.json_parse(mock.requests[5].payload)
            @test !haskey(body, "prompt_mode")
            @test !haskey(body, "reasoning_effort")
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "long tool call id normalized consistently" begin
        long_id = "abcdefghijklmnopqrst"
        tool_sse = sse_body([
            mistral_chunk(Dict{String,Any}(
                "tool_calls" => Any[Dict{String,Any}(
                    "index" => 0,
                    "id" => long_id,
                    "function" => Dict{String,Any}(
                        "name" => "get_weather",
                        "arguments" => AI.json_write(Dict{String,Any}("city" => "Paris"))))]); id="resp_tool"),
            mistral_chunk(Dict{String,Any}(), finish_reason="tool_calls"),
            mistral_done(),
        ])
        text_sse = sse_body([
            mistral_chunk(Dict{String,Any}("content" => "done"), finish_reason="stop"),
            mistral_done(),
        ])
        mock = start_mock_server(responses=[
            (status=200, body=tool_sse),
            (status=200, body=text_sse),
        ])
        try
            model = mistral_test_model(mock)
            ctx = AI.LLMContext(AI.AbstractMessage[
                AI.SystemMessage(""),
                AI.UserMessage("weather?"),
                AI.AssistantMessage(AI.AbstractContent[
                    AI.ToolCall(long_id, "get_weather", Dict{String,Any}("city" => "Paris"))]),
                AI.ToolResultMessage(long_id, "get_weather", "sunny"),
            ])
            events = collect(AI.stream(model, ctx, mistral_test_opts()))

            body1 = AI.json_parse(mock.requests[1].payload)
            request_id = body1["messages"][2]["tool_calls"][1]["id"]
            @test length(request_id) == 9
            @test body1["messages"][3]["tool_call_id"] == request_id

            @test events[end] isa AI.DoneEvent
            @test events[end].reason == "toolUse"
            ends = filter(e -> e isa AI.ToolCallEndEvent, events)
            @test length(ends) == 1
            call = ends[1].tool_call
            @test length(call.id) == 9
            @test call.id == request_id
            @test call.arguments["city"] == "Paris"

            replay = AI.LLMContext(AI.AbstractMessage[
                AI.SystemMessage(""),
                AI.UserMessage("again"),
                events[end].message,
                AI.ToolResultMessage(call.id, "get_weather", "rainy"),
            ])
            collect(AI.stream(model, replay, mistral_test_opts()))
            body2 = AI.json_parse(mock.requests[2].payload)
            tool_message = only(filter(m -> m["role"] == "tool", body2["messages"]))
            @test tool_message["tool_call_id"] == call.id
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "normalized tool id collision is resolved" begin
        first_id = "abcdefgh!"
        second_id = "abcdefgh?"
        sse = sse_body([mistral_chunk(Dict{String,Any}(), finish_reason="stop"), mistral_done()])
        mock = start_mock_server(body=sse)
        try
            model = mistral_test_model(mock)
            ctx = AI.LLMContext(AI.AbstractMessage[
                AI.SystemMessage(""),
                AI.AssistantMessage(AI.AbstractContent[
                    AI.ToolCall(first_id, "alpha", Dict{String,Any}()),
                    AI.ToolCall(second_id, "beta", Dict{String,Any}()),
                ]),
                AI.ToolResultMessage(first_id, "alpha", "a"),
                AI.ToolResultMessage(second_id, "beta", "b"),
            ])
            collect(AI.stream(model, ctx, mistral_test_opts()))

            body = AI.json_parse(mock.requests[1].payload)
            ids = [call["id"] for call in body["messages"][1]["tool_calls"]]
            @test length(ids) == 2
            @test length(ids[1]) == 9
            @test length(ids[2]) == 9
            @test ids[1] != ids[2]
            @test body["messages"][2]["tool_call_id"] == ids[1]
            @test body["messages"][3]["tool_call_id"] == ids[2]

            # Same input always derives the same pair of ids.
            second_mock = start_mock_server(body=sse)
            try
                second_model = mistral_test_model(second_mock)
                collect(AI.stream(second_model, ctx, mistral_test_opts()))
            finally
                stop_mock_server!(second_mock)
            end
            again = AI.json_parse(second_mock.requests[1].payload)
            again_ids = [call["id"] for call in again["messages"][1]["tool_calls"]]
            @test again_ids == ids
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "stream mapping, usage and DONE" begin
        sse = sse_body([
            mistral_chunk(Dict{String,Any}("content" => Any[Dict{String,Any}(
                "type" => "thinking",
                "thinking" => Any[Dict{String,Any}("type" => "text", "text" => "pondering")])]);
                id="resp_5"),
            mistral_chunk(Dict{String,Any}("content" => "Hello")),
            mistral_chunk(Dict{String,Any}(),
                finish_reason="stop",
                usage=Dict{String,Any}(
                    "prompt_tokens" => 100,
                    "completion_tokens" => 5,
                    "total_tokens" => 105,
                    "prompt_tokens_details" => Dict{String,Any}("cached_tokens" => 40))),
            mistral_done(),
        ])
        mock = start_mock_server(body=sse)
        try
            model = mistral_test_model(mock)
            ctx = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""), AI.UserMessage("think")])
            events = collect(AI.stream(model, ctx, mistral_test_opts()))

            thinking = filter(e -> e isa AI.ThinkingDeltaEvent, events)
            @test length(thinking) == 1
            @test thinking[1].delta == "pondering"
            text = filter(e -> e isa AI.TextDeltaEvent, events)
            @test length(text) == 1
            @test text[1].delta == "Hello"
            @test !any(e -> e isa AI.ErrorEvent, events)
            @test events[end] isa AI.DoneEvent
            @test events[end].reason == "stop"

            final = events[end].message
            @test final.response_id == "resp_5"
            @test final.usage.input == 60
            @test final.usage.output == 5
            @test final.usage.cache_read == 40
            @test final.usage.total_tokens == 105
            @test final.usage.cost.total > 0
            @test final.duration_ms isa Int
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "finish_reason error is an error event" begin
        sse = sse_body([mistral_chunk(Dict{String,Any}(), finish_reason="error"), mistral_done()])
        mock = start_mock_server(body=sse)
        try
            model = mistral_test_model(mock)
            ctx = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""), AI.UserMessage("hi")])
            events = collect(AI.stream(model, ctx, mistral_test_opts()))
            @test events[end] isa AI.ErrorEvent
            @test events[end].reason == "error"
            @test occursin("server error", events[end].error.error_message)
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "error body is bounded and status retained" begin
        long_body = repeat("x", 5000)
        mock = start_mock_server(status=400, body=long_body,
                                 headers=Pair{String,String}["content-type" => "application/json"])
        try
            model = mistral_test_model(mock)
            ctx = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""), AI.UserMessage("hi")])
            events = collect(AI.stream(model, ctx, mistral_test_opts(max_retries=2)))
            @test length(mock.requests) == 1
            @test events[end] isa AI.ErrorEvent
            message = events[end].error.error_message
            @test message == "Mistral API error (400): " * repeat("x", 4000)
            @test length(message) < length(long_body) + 64
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "retry happens before the first event" begin
        sse = sse_body([
            mistral_chunk(Dict{String,Any}("content" => "recovered")),
            mistral_chunk(Dict{String,Any}(), finish_reason="stop"),
            mistral_done(),
        ])
        mock = start_mock_server(responses=[
            (status=500, body="temporary failure"),
            (status=200, body=sse),
        ])
        try
            model = mistral_test_model(mock)
            ctx = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""), AI.UserMessage("hi")])
            events = collect(AI.stream(model, ctx,
                mistral_test_opts(max_retries=2, max_retry_delay_ms=1)))
            @test length(mock.requests) == 2
            @test !any(e -> e isa AI.ErrorEvent, events)
            @test events[end] isa AI.DoneEvent
            @test events[end].reason == "stop"
            @test any(e -> e isa AI.TextDeltaEvent && e.delta == "recovered", events)
        finally
            stop_mock_server!(mock)
        end
    end
end
