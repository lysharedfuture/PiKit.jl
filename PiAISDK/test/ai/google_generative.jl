if !isdefined(AI, :stream_google_generative)
    Base.include(AI, joinpath(dirname(pathof(AI)), "providers", "google.jl"))
end

@testset "google-generative-ai provider" begin
    chunks = [
        Dict("candidates" => [Dict("content" => Dict("role" => "model", "parts" => [
            Dict("text" => "Let me think", "thought" => true, "thoughtSignature" => "c2lnMQ=="),
        ]))], "responseId" => "resp_1"),
        Dict("candidates" => [Dict("content" => Dict("role" => "model", "parts" => [
            Dict("text" => " more", "thought" => true),
        ]))]),
        Dict("candidates" => [Dict("content" => Dict("role" => "model", "parts" => [
            Dict("text" => "Hello"),
        ]))]),
        Dict("candidates" => [Dict(
            "content" => Dict("role" => "model", "parts" => [
                Dict("functionCall" => Dict("name" => "read", "args" => Dict("path" => "a.txt"),
                                            "id" => "call_1"),
                     "thoughtSignature" => "c2lnMg=="),
            ]),
            "finishReason" => "STOP",
        )],
        "usageMetadata" => Dict("promptTokenCount" => 10, "cachedContentTokenCount" => 2,
                                "candidatesTokenCount" => 5, "thoughtsTokenCount" => 3,
                                "totalTokenCount" => 18)),
    ]
    body = sse_body([AI.json_write(c) for c in chunks])
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gemini-3-pro-preview", "Gemini 3 Pro", "google-generative-ai", "google",
                         "http://127.0.0.1:$(mock.port)/v1beta"; reasoning=true, max_tokens=64,
                         cost=AI.ModelCost(1.0, 2.0, 0.5, 0.0),
                         compat=Dict{String,Any}("supportsThinking" => true, "toolChoice" => :any))
        tool = Dict{String,Any}(
            "name" => "read", "description" => "read a file",
            "parameters" => Dict{String,Any}(
                "type" => "object",
                "properties" => Dict{String,Any}("path" => Dict{String,Any}("type" => "string"))))
        ctx = AI.LLMContext(AI.AbstractMessage[
            AI.SystemMessage("be nice"; tools_added=[tool]),
            AI.UserMessage("hi"),
            AI.AssistantMessage(AI.AbstractContent[
                AI.ThinkingContent("prior"; thinking_signature="c2lnMA=="),
                AI.ToolCall("call_0", "read", Dict{String,Any}("path" => "b.txt");
                            thought_signature="c2lnAA=="),
            ]; api="google-generative-ai", provider="google", model="gemini-3-pro-preview",
               stop_reason="toolUse"),
            AI.ToolResultMessage("call_0", "read", AI.AbstractContent[AI.TextContent("ok")]),
        ])
        opts = AI.StreamOptions(api_key="test-key", max_retries=0, reasoning="high")
        events = collect(AI.stream_google_generative(model, ctx, opts))
        types = [typeof(e) for e in events]
        @test types[1] == AI.StartEvent
        @test AI.ThinkingStartEvent in types
        @test AI.ThinkingDeltaEvent in types
        @test AI.ThinkingEndEvent in types
        @test AI.TextStartEvent in types
        @test AI.TextDeltaEvent in types
        @test AI.TextEndEvent in types
        @test AI.ToolCallStartEvent in types
        @test AI.ToolCallDeltaEvent in types
        @test AI.ToolCallEndEvent in types
        @test events[end] isa AI.DoneEvent
        @test events[end].reason == "toolUse"

        msg = events[end].message
        @test msg.response_id == "resp_1"
        @test msg.usage.input == 8
        @test msg.usage.cache_read == 2
        @test msg.usage.output == 8
        @test msg.usage.reasoning == 3
        @test msg.usage.total_tokens == 18
        @test msg.usage.cost.total > 0

        thinking = [c for c in msg.content if c isa AI.ThinkingContent]
        @test length(thinking) == 1
        @test thinking[1].thinking == "Let me think more"
        @test thinking[1].thinking_signature == "c2lnMQ=="

        texts = [c for c in msg.content if c isa AI.TextContent]
        @test length(texts) == 1
        @test texts[1].text == "Hello"

        calls = [c for c in msg.content if c isa AI.ToolCall]
        @test length(calls) == 1
        @test calls[1].id == "call_1"
        @test calls[1].name == "read"
        @test calls[1].arguments["path"] == "a.txt"
        @test calls[1].thought_signature == "c2lnMg=="

        @test mock.requests[1].target ==
              "/v1beta/models/gemini-3-pro-preview:streamGenerateContent?alt=sse"
        headers = Dict(lowercase(String(k)) => String(v) for (k, v) in mock.requests[1].headers)
        @test headers["x-goog-api-key"] == "test-key"
        @test !haskey(headers, "authorization")

        req = request_json(mock)
        @test req["systemInstruction"]["parts"][1]["text"] == "be nice"
        contents = req["contents"]
        @test length(contents) == 3
        @test contents[1]["role"] == "user"
        @test contents[1]["parts"][1]["text"] == "hi"
        @test contents[2]["role"] == "model"
        prior_thought = [p for p in contents[2]["parts"] if get(p, "thought", false) === true][1]
        @test prior_thought["text"] == "prior"
        @test prior_thought["thoughtSignature"] == "c2lnMA=="
        prior_call = [p for p in contents[2]["parts"] if haskey(p, "functionCall")][1]
        @test prior_call["functionCall"]["name"] == "read"
        @test prior_call["functionCall"]["id"] == "call_0"
        @test prior_call["thoughtSignature"] == "c2lnAA=="
        @test contents[3]["role"] == "user"
        response = [p for p in contents[3]["parts"] if haskey(p, "functionResponse")][1]
        @test response["functionResponse"]["name"] == "read"
        @test response["functionResponse"]["id"] == "call_0"
        @test response["functionResponse"]["response"]["output"] == "ok"

        declarations = req["tools"][1]["functionDeclarations"]
        @test length(declarations) == 1
        @test declarations[1]["name"] == "read"
        @test declarations[1]["parameters"]["type"] == "object"
        @test req["toolConfig"]["functionCallingConfig"]["mode"] == "ANY"
        @test req["generationConfig"]["maxOutputTokens"] == 64
        @test req["generationConfig"]["thinkingConfig"]["includeThoughts"] === true
        @test req["generationConfig"]["thinkingConfig"]["thinkingLevel"] == "HIGH"
        @test !haskey(req["generationConfig"], "temperature")
    finally
        stop_mock_server!(mock)
    end

    # unsupported thinking is omitted instead of failing the request
    body = sse_body([AI.json_write(Dict(
        "candidates" => [Dict("content" => Dict("parts" => [Dict("text" => "ok")]),
                              "finishReason" => "STOP")],
        "usageMetadata" => Dict("promptTokenCount" => 1, "candidatesTokenCount" => 1)))])
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gemini-2.5-flash", "Gemini 2.5 Flash", "google-generative-ai", "google",
                         "http://127.0.0.1:$(mock.port)/v1beta"; reasoning=false)
        out = collect(AI.stream_google_generative(model,
            AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
            AI.StreamOptions(api_key="k", max_retries=0, reasoning="high")))
        @test out[end] isa AI.DoneEvent
        req = request_json(mock)
        @test !haskey(req["generationConfig"], "thinkingConfig")
    finally
        stop_mock_server!(mock)
    end

    # budget-based thinking for Gemini 2.5
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gemini-2.5-flash", "Gemini 2.5 Flash", "google-generative-ai", "google",
                         "http://127.0.0.1:$(mock.port)/v1beta"; reasoning=true)
        out = collect(AI.stream_google_generative(model,
            AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
            AI.StreamOptions(api_key="k", max_retries=0, reasoning="low")))
        @test out[end] isa AI.DoneEvent
        req = request_json(mock)
        @test req["generationConfig"]["thinkingConfig"]["thinkingBudget"] == 2048
        @test req["generationConfig"]["thinkingConfig"]["includeThoughts"] === true
    finally
        stop_mock_server!(mock)
    end

    # SAFETY finish maps to an error carrying the reason
    safety = sse_body([AI.json_write(Dict(
        "candidates" => [Dict("content" => Dict("parts" => [Dict("text" => "partial")]),
                              "finishReason" => "SAFETY")]))])
    mock = start_mock_server(body=safety)
    try
        model = AI.Model("gemini-2.5-flash", "Gemini 2.5 Flash", "google-generative-ai", "google",
                         "http://127.0.0.1:$(mock.port)/v1beta")
        out = collect(AI.stream_google_generative(model,
            AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
            AI.StreamOptions(api_key="k", max_retries=0)))
        @test out[end] isa AI.ErrorEvent
        @test out[end].error.stop_reason == "error"
        @test occursin("SAFETY", out[end].error.error_message)
    finally
        stop_mock_server!(mock)
    end

    # in-stream error object terminates with an error event
    failure = sse_body([AI.json_write(Dict("error" => Dict(
        "code" => 400, "message" => "bad request", "status" => "INVALID_ARGUMENT")))])
    mock = start_mock_server(body=failure)
    try
        model = AI.Model("gemini-2.5-flash", "Gemini 2.5 Flash", "google-generative-ai", "google",
                         "http://127.0.0.1:$(mock.port)/v1beta")
        out = collect(AI.stream_google_generative(model,
            AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
            AI.StreamOptions(api_key="k", max_retries=0)))
        @test out[end] isa AI.ErrorEvent
        @test occursin("bad request", out[end].error.error_message)
    finally
        stop_mock_server!(mock)
    end

    # environment API key fallback
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gemini-2.5-flash", "Gemini 2.5 Flash", "google-generative-ai", "google",
                         "http://127.0.0.1:$(mock.port)/v1beta")
        opts = AI.StreamOptions(max_retries=0,
                                env=Dict{String,String}("GEMINI_API_KEY" => "env-key"))
        out = collect(AI.stream_google_generative(model,
            AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        @test out[end] isa AI.DoneEvent
        headers = Dict(lowercase(String(k)) => String(v) for (k, v) in mock.requests[1].headers)
        @test headers["x-goog-api-key"] == "env-key"
    finally
        stop_mock_server!(mock)
    end

    # missing API key fails before any HTTP request
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gemini-2.5-flash", "Gemini 2.5 Flash", "google-generative-ai", "google",
                         "http://127.0.0.1:$(mock.port)/v1beta")
        out = withenv("GEMINI_API_KEY" => nothing, "GOOGLE_API_KEY" => nothing) do
            collect(AI.stream_google_generative(model,
                AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]),
                AI.StreamOptions(max_retries=0)))
        end
        @test out[end] isa AI.ErrorEvent
        @test occursin("API key", out[end].error.error_message)
        @test isempty(mock.requests)
    finally
        stop_mock_server!(mock)
    end
end
