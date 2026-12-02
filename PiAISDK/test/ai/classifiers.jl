@testset "openai-decisions" begin
    body = AI.json_write(Dict(
        "answers" => [
            Dict("name" => "pick", "type" => "choice", "choice" => "b",
                 "probabilities" => [Dict("value" => "a", "probability" => 0.1),
                                     Dict("value" => "b", "probability" => 0.9)]),
            Dict("name" => "severity", "type" => "score", "score" => 0.7, "confidence" => 0.8),
            Dict("name" => "ok", "type" => "predicate", "probability" => 0.9),
        ],
        "usage" => Dict("input_tokens" => 5, "output_tokens" => 2, "total_tokens" => 7)))
    mock = start_mock_server(body=body, headers=["content-type" => "application/json"])
    try
        model = AI.Model("dec", "Decisions", "openai-decisions", "openai",
                         "http://127.0.0.1:$(mock.port)"; type="classifier")
        ctx = AI.ClassifierContext(Dict("value" => 1);
            questions=Dict(
                "pick" => AI.ClassifierQuestion("pick"; instructions="choose",
                    criteria=Dict("a" => "first", "b" => "second")),
                "severity" => AI.ClassifierQuestion("severity"; type="score",
                    instructions="rate", levels=["low", "high"]),
                "ok" => AI.ClassifierQuestion("ok"; type="bool", instructions="is it ok?",
                    true_meaning="good", false_meaning="bad")))
        out = AI.classify(model, ctx, AI.StreamOptions(api_key="sk"))
        @test out.stop_reason == "stop"
        @test out.answers["pick"].label == "b"
        @test out.answers["pick"].confidence == 0.9
        @test out.answers["severity"].score == 0.7
        @test out.answers["ok"].label == "true"
        @test out.usage.total_tokens == 7
        req = request_json(mock)
        @test req["input"] == AI.json_write(Dict("value" => 1))
        questions = Dict(q["name"] => q for q in req["questions"])
        @test questions["pick"]["type"] == "choice"
        @test questions["pick"]["choices"][1]["value"] == "a"
        @test questions["severity"]["type"] == "score"
        @test questions["ok"]["type"] == "predicate"
        @test occursin("good", questions["ok"]["instructions"])
    finally
        stop_mock_server!(mock)
    end
end

@testset "openai-decisions rejects oauth and >128 images" begin
    model = AI.Model("dec", "Decisions", "openai-decisions", "openai", "http://127.0.0.1:1";
                     type="classifier",
                     compat=Dict{String,Any}("authType" => "oauth"))
    ctx = AI.ClassifierContext(Dict("x" => 1);
        questions=Dict("q" => AI.ClassifierQuestion("q"; criteria=Dict("a" => ""))))
    out = AI.classify(model, ctx)
    @test out.stop_reason == "error"
    @test occursin("oauth", out.error_message)

    many = AI.Model("dec", "Decisions", "openai-decisions", "openai", "http://127.0.0.1:1";
                    type="classifier")
    imgs = [AI.ImageContent("AAAA", "image/png") for _ in 1:129]
    ctx2 = AI.ClassifierContext(Dict("x" => 1); images=imgs,
        questions=Dict("q" => AI.ClassifierQuestion("q"; criteria=Dict("a" => ""))))
    out2 = AI.classify(many, ctx2)
    @test out2.stop_reason == "error"
    @test occursin("128", out2.error_message)
end

@testset "llama-cpp-classify" begin
    completion = AI.json_write(Dict(
        "completion_probabilities" => [Dict("probs" => [
            Dict("tok_str" => "Yes", "prob" => 0.8),
            Dict("tok_str" => "No", "prob" => 0.2)])],
        "tokens_evaluated" => 12, "tokens_predicted" => 1))
    mock = start_mock_server(responses=[
        (body=AI.json_write(Dict("tokens" => [1])),),
        (body=AI.json_write(Dict("tokens" => [2])),),
        (body=AI.json_write(Dict("prompt" => "rendered")),),
        (body=completion,),
    ], headers=["content-type" => "application/json"])
    try
        model = AI.Model("llama", "Llama", "llama-cpp-classify", "llama.cpp",
                         "http://127.0.0.1:$(mock.port)"; type="classifier")
        ctx = AI.ClassifierContext(Dict("x" => 1);
            questions=Dict("ok" => AI.ClassifierQuestion("ok"; type="bool",
                instructions="is it ok?")))
        out = AI.classify(model, ctx)
        @test out.stop_reason == "stop"
        @test out.answers["ok"].label == "true"
        @test out.answers["ok"].confidence ≈ exp(0.8)/(exp(0.8)+exp(0.2))
        @test out.usage.total_tokens == 13
        @test length(mock.requests) == 4
        @test occursin("rendered", mock.requests[4].payload)
    finally
        stop_mock_server!(mock)
    end
end

@testset "model catalog type filter" begin
    @test AI.find_model("gemini-2.5-flash"; type="chat") !== nothing
    @test AI.find_model("gemini-2.5-flash"; type="classifier") === nothing
end

@testset "pi-decision" begin
    body = AI.json_write(Dict(
        "answers" => Dict(
            "pick" => Dict("type" => "choice", "choice" => "a",
                           "probabilities" => Dict("a" => 0.8, "b" => 0.2)),
            "ok" => Dict("type" => "predicate", "probability" => 0.9),
        ),
        "responseId" => "gen-1",
        "usage" => Dict("input" => 3, "output" => 1,
                        "cost" => Dict("total" => 0.01, "totalFromProvider" => true)),
    ))
    mock = start_mock_server(body=body, headers=["content-type" => "application/json"])
    try
        model = AI.Model("decision", "Decision", "pi-decision", "radius",
                         "http://127.0.0.1:$(mock.port)"; type="classifier")
        ctx = AI.ClassifierContext(Dict("value" => 1);
            questions=Dict(
                "pick" => AI.ClassifierQuestion("pick"; criteria=Dict("a" => "", "b" => "")),
                "ok" => AI.ClassifierQuestion("ok"; type="bool", instructions="ok?")))
        out = AI.classify(model, ctx, AI.StreamOptions(api_key="sk"; session_id="s1"))
        @test out.stop_reason == "stop"
        @test out.response_id == "gen-1"
        @test out.answers["pick"].label == "a"
        @test out.usage.cost.total == 0.01
        @test out.usage.cost.total_from_provider === true
        req = request_json(mock)
        @test req["model"] == "decision"
        @test req["options"]["sessionId"] == "s1"
        @test req["context"]["state"]["value"] == 1
    finally
        stop_mock_server!(mock)
    end
end
