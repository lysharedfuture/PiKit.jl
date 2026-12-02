@testset "constrained sampling" begin
    function tool(sampling)
        Dict{String,Any}(
            "name" => "edit",
            "description" => "edit a file",
            "parameters" => Dict{String,Any}(
                "type" => "object",
                "properties" => Dict{String,Any}("path" => Dict{String,Any}("type" => "string")),
            ),
            "constrained_sampling" => AI.constrained_sampling_json(sampling),
        )
    end
    function body_for(model, tools)
        ctx = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""; tools_added = tools)])
        return AI.build_openai_body(model, ctx, AI.StreamOptions())
    end
    model(compat) = AI.Model("gpt-test", "GPT Test", "openai-completions", "openai",
                             "http://127.0.0.1:1"; context_window = 128_000, max_tokens = 1024,
                             compat = compat)

    strict_model = model(Dict{String,Any}("supportsStrictMode" => true))
    body = body_for(strict_model, [tool(AI.json_schema_sampling(:prefer))])
    sent = body["tools"][1]
    @test sent["type"] == "function"
    @test sent["function"]["strict"] === true
    @test sent["function"]["parameters"]["additionalProperties"] === false
    @test sent["function"]["parameters"]["required"] == ["path"]
    @test sent["function"]["parameters"]["properties"]["path"]["anyOf"][2]["type"] == "null"

    unsupported = Dict{String,Any}("type" => "object",
        "properties" => Dict{String,Any}("path" => Dict{String,Any}("oneOf" => Any[Dict("type" => "string")])))
    prefer_tool = Dict{String,Any}("name" => "x", "parameters" => unsupported,
        "constrained_sampling" => AI.constrained_sampling_json(AI.json_schema_sampling(:prefer)))
    fallback = body_for(strict_model, [prefer_tool])["tools"][1]["function"]
    @test fallback["strict"] === false
    @test fallback["parameters"] == unsupported

    require_tool = Dict{String,Any}("name" => "x", "parameters" => unsupported,
        "constrained_sampling" => AI.constrained_sampling_json(AI.json_schema_sampling(:require)))
    @test_throws ArgumentError body_for(strict_model, [require_tool])

    no_strict = model(Dict{String,Any}("supportsStrictMode" => false))
    omitted = body_for(no_strict, [tool(AI.json_schema_sampling(:prefer))])["tools"][1]["function"]
    @test !haskey(omitted, "strict")
    @test_throws ArgumentError body_for(no_strict, [tool(AI.json_schema_sampling(:require))])

    grammar_schema = Dict{String,Any}(
        "type" => "object",
        "properties" => Dict{String,Any}("input" => Dict{String,Any}("type" => "string")),
        "required" => ["input"],
    )
    grammar_tool = Dict{String,Any}("name" => "script", "description" => "script",
        "parameters" => grammar_schema,
        "constrained_sampling" => AI.constrained_sampling_json(
            AI.grammar_sampling(openai_lark = "start: /[a-z]+/")))
    grammar_model = model(Dict{String,Any}("supportsOpenAIGrammarTools" => true))
    custom = body_for(grammar_model, [grammar_tool])["tools"][1]
    @test custom["type"] == "custom"
    @test custom["custom"]["format"]["grammar"]["syntax"] == "lark"
    @test custom["custom"]["format"]["grammar"]["definition"] == "start: /[a-z]+/"

    no_grammar = body_for(strict_model, [grammar_tool])["tools"][1]
    @test no_grammar["type"] == "function"

    bad_grammar = Dict{String,Any}("name" => "bad", "parameters" => Dict{String,Any}(
            "type" => "object", "properties" => Dict{String,Any}("x" => Dict{String,Any}("type" => "number"))),
        "constrained_sampling" => AI.constrained_sampling_json(
            AI.grammar_sampling(openai_regex = raw"^[0-9]+$")))
    @test_throws ArgumentError body_for(grammar_model, [bad_grammar])
end

@testset "google strict tools" begin
    schema = Dict{String,Any}("type" => "object",
        "properties" => Dict{String,Any}("path" => Dict{String,Any}("type" => "string")))
    t = Dict{String,Any}("name" => "read", "description" => "read",
        "parameters" => schema,
        "constrained_sampling" => AI.constrained_sampling_json(AI.json_schema_sampling(:prefer)))
    model = AI.Model("vendor-gemini-4-argon", "Gemini", "google-generative-ai", "google",
                     "http://127.0.0.1:1"; context_window=128_000, max_tokens=1024)
    ctx = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""; tools_added=[t])])
    body = AI.build_google_body(model, ctx, AI.StreamOptions())
    @test body["toolConfig"]["functionCallingConfig"]["mode"] == "VALIDATED"
    @test body["tools"][1]["functionDeclarations"][1]["parameters"]["additionalProperties"] === false

    disabled = AI.Model("vendor-gemini-4-argon", "Gemini", "google-generative-ai", "google",
                        "http://127.0.0.1:1"; context_window=128_000, max_tokens=1024,
                        compat=Dict{String,Any}("supportsStrictMode" => false))
    body2 = AI.build_google_body(disabled, ctx, AI.StreamOptions())
    @test !haskey(body2, "toolConfig")
end
