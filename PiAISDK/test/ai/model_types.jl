@testset "model metadata" begin
    m = AI.Model("img-1", "Image", "openrouter-images", "openrouter", "http://x";
                 type="image", output=["image"], prompt_cache=Dict("short" => 60, "long" => 3600),
                 input_limits=Dict("max_images" => 128),
                 sampling_params_by_thinking_level=Dict("low" => Dict("temperature" => 0.2)))
    @test m.type == "image"
    @test m.output == ["image"]
    @test m.prompt_cache["long"] == 3600
    @test m.input_limits["max_images"] == 128
    @test m.sampling_params_by_thinking_level["low"]["temperature"] == 0.2

    # catalog lookup can filter by model type
    chat = AI.Model("c", "chat", "openai-completions", "x", "http://x")
    image = AI.Model("i", "image", "openrouter-images", "x", "http://x"; type="image")
    found = AI.find_model("i"; models=[chat, image], type="image")
    @test found === image
    @test AI.find_model("c"; models=[chat, image], type="image") === nothing

    # tiered cost uses the highest threshold crossed, applied to the whole request
    cost = AI.ModelCost(1.0, 2.0, 0.5, 0.0, [
        Dict{String,Any}("inputTokensAbove" => 100_000, "input" => 2.0, "output" => 4.0),
        Dict{String,Any}("inputTokensAbove" => 150_000, "input" => 3.0, "output" => 6.0),
    ])
    usage = AI.Usage(input=200_000, output=1_000)
    AI.apply_cost!(usage, cost)
    @test usage.cost.input == 0.6
    @test usage.cost.output == 0.006
end
