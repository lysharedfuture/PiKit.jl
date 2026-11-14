@testset "openrouter-images" begin
    body = AI.json_write(Dict(
        "choices" => [Dict("message" => Dict("content" => "drawn",
            "images" => [Dict("image_url" => Dict("url" => "data:image/png;base64,AAAA"))]))],
        "usage" => Dict("prompt_tokens" => 10, "completion_tokens" => 20, "total_tokens" => 30)))
    mock = start_mock_server(body=body, headers=["content-type" => "application/json"])
    try
        model = AI.Model("img", "Image", "openrouter-images", "openrouter",
                         "http://127.0.0.1:$(mock.port)"; type="image",
                         output=["image", "text"], cost=AI.ModelCost(1.0, 2.0, 0.0, 0.0))
        ctx = AI.LLMContext(AI.AbstractMessage[AI.UserMessage("draw a cat")])
        out = AI.generate_image(model, ctx, AI.StreamOptions(api_key="sk"))
        @test out.stop_reason == "stop"
        images = [c for c in out.content if c isa AI.ImageContent]
        @test length(images) == 1
        @test images[1].mime_type == "image/png"
        @test images[1].data == "AAAA"
        @test AI.content_text(out.content) == "drawn"
        @test out.usage.total_tokens == 30
        req = request_json(mock)
        @test req["modalities"] == ["image", "text"]
        @test req["messages"][1]["content"][1]["text"] == "draw a cat"
    finally
        stop_mock_server!(mock)
    end
end

@testset "openrouter-images no image" begin
    mock = start_mock_server(body=AI.json_write(Dict("choices" => [Dict("message" => Dict("content" => "no"))])),
                             headers=["content-type" => "application/json"])
    try
        model = AI.Model("img", "Image", "openrouter-images", "openrouter",
                         "http://127.0.0.1:$(mock.port)"; type="image")
        out = AI.generate_image(model, AI.LLMContext(AI.AbstractMessage[AI.UserMessage("x")]))
        @test out.stop_reason == "error"
        @test occursin("no images", out.error_message)
    finally
        stop_mock_server!(mock)
    end
end


@testset "images/chat type boundaries" begin
    image_model = AI.Model("img", "Image", "openrouter-images", "openrouter", "http://127.0.0.1:1";
                           type="image")
    chat = AI.Model("chat", "Chat", "openai-completions", "openai", "http://127.0.0.1:1")
    ctx = AI.LLMContext(AI.AbstractMessage[AI.UserMessage("x")])
    events = collect(AI.stream(image_model, ctx, AI.StreamOptions(max_retries=0)))
    @test events[end] isa AI.ErrorEvent
    @test occursin("type", String(events[end].error.error_message))
    out = AI.generate_image(chat, ctx)
    @test out.stop_reason == "error"
    cl = AI.classify(chat, AI.ClassifierContext(Dict("x" => 1);
        questions=Dict("q" => AI.ClassifierQuestion("q"; criteria=Dict("a" => "")))))
    @test cl.stop_reason == "error"
end
