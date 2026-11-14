if !isdefined(AI, :stream_google_vertex)
    Base.include(AI, joinpath(dirname(pathof(AI)), "providers", "google.jl"))
end

@testset "google-vertex provider" begin
    default_model = AI.Model("gemini-2.5-pro", "Gemini 2.5 Pro", "google-vertex", "google", "")
    @test AI._google_vertex_url(default_model, "proj", "us-central1") ==
          "https://us-central1-aiplatform.googleapis.com/v1/projects/proj/locations/us-central1/" *
          "publishers/google/models/gemini-2.5-pro:streamGenerateContent?alt=sse"
    custom_model = AI.Model("gemini-2.5-pro", "Gemini 2.5 Pro", "google-vertex", "google",
                            "https://example.test/v1/projects/p/locations/l")
    @test AI._google_vertex_url(custom_model, "p", "l") ==
          "https://example.test/v1/projects/p/locations/l/publishers/google/models/" *
          "gemini-2.5-pro:streamGenerateContent?alt=sse"

    chunks = [
        Dict("candidates" => [Dict("content" => Dict("role" => "model",
                                                     "parts" => [Dict("text" => "Hello")]),
                                     "finishReason" => "STOP")],
             "usageMetadata" => Dict("promptTokenCount" => 4, "candidatesTokenCount" => 2,
                                     "totalTokenCount" => 6)),
    ]
    body = sse_body([AI.json_write(c) for c in chunks])

    # explicit project/location in compat + Bearer token from api_key
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gemini-2.5-pro", "Gemini 2.5 Pro", "google-vertex", "google",
                         "http://127.0.0.1:$(mock.port)";
                         compat=Dict{String,Any}("project" => "proj",
                                                 "location" => "us-central1"))
        ctx = AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")])
        # an explicit token must bypass GOOGLE_APPLICATION_CREDENTIALS/ADC
        out = collect(AI.stream_google_vertex(model, ctx,
            AI.StreamOptions(api_key="tok", max_retries=0, env=Dict{String,String}(
                "GOOGLE_APPLICATION_CREDENTIALS" => "/nonexistent/service-account.json"))))
        @test out[end] isa AI.DoneEvent
        @test out[end].reason == "stop"
        @test out[end].message.usage.input == 4
        @test out[end].message.usage.output == 2
        @test mock.requests[1].target ==
              "/projects/proj/locations/us-central1/publishers/google/models/" *
              "gemini-2.5-pro:streamGenerateContent?alt=sse"
        headers = Dict(lowercase(String(k)) => String(v) for (k, v) in mock.requests[1].headers)
        @test headers["authorization"] == "Bearer tok"
        @test !haskey(headers, "x-goog-api-key")
        req = request_json(mock)
        @test req["contents"][1]["role"] == "user"
        @test req["contents"][1]["parts"][1]["text"] == "hi"
        @test !haskey(req, "systemInstruction")
    finally
        stop_mock_server!(mock)
    end

    # project/location and access token from options env
    mock = start_mock_server(body=body)
    try
        model = AI.Model("gemini-2.5-pro", "Gemini 2.5 Pro", "google-vertex", "google",
                         "http://127.0.0.1:$(mock.port)")
        opts = AI.StreamOptions(max_retries=0, env=Dict{String,String}(
            "GOOGLE_CLOUD_PROJECT" => "env-proj",
            "GOOGLE_CLOUD_LOCATION" => "europe-west1",
            "GOOGLE_VERTEX_ACCESS_TOKEN" => "env-token"))
        out = collect(AI.stream_google_vertex(model,
            AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        @test out[end] isa AI.DoneEvent
        @test mock.requests[1].target ==
              "/projects/env-proj/locations/europe-west1/publishers/google/models/" *
              "gemini-2.5-pro:streamGenerateContent?alt=sse"
        headers = Dict(lowercase(String(k)) => String(v) for (k, v) in mock.requests[1].headers)
        @test headers["authorization"] == "Bearer env-token"
    finally
        stop_mock_server!(mock)
    end

    # missing project or location never reaches HTTP
    mock = start_mock_server(body=body)
    try
        ctx = AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")])
        only_location = AI.Model("gemini-2.5-pro", "Gemini 2.5 Pro", "google-vertex", "google",
                                 "http://127.0.0.1:$(mock.port)";
                                 compat=Dict{String,Any}("location" => "us-central1"))
        out = withenv("GOOGLE_CLOUD_PROJECT" => nothing, "GCLOUD_PROJECT" => nothing) do
            collect(AI.stream_google_vertex(only_location, ctx,
                AI.StreamOptions(api_key="tok", max_retries=0)))
        end
        @test out[end] isa AI.ErrorEvent
        @test occursin("project", lowercase(out[end].error.error_message))

        only_project = AI.Model("gemini-2.5-pro", "Gemini 2.5 Pro", "google-vertex", "google",
                                "http://127.0.0.1:$(mock.port)";
                                compat=Dict{String,Any}("project" => "proj"))
        out = withenv("GOOGLE_CLOUD_LOCATION" => nothing) do
            collect(AI.stream_google_vertex(only_project, ctx,
                AI.StreamOptions(api_key="tok", max_retries=0)))
        end
        @test out[end] isa AI.ErrorEvent
        @test occursin("location", lowercase(out[end].error.error_message))
        @test isempty(mock.requests)
    finally
        stop_mock_server!(mock)
    end

    # service-account ADC without the OpenSSL extension fails before HTTP
    mock = start_mock_server(body=body)
    saved_hook = AI._GOOGLE_ADC_HOOK[]
    try
        AI._GOOGLE_ADC_HOOK[] = nothing
        @test AI.google_adc_supported() === false
        fallback = try
            AI.service_account_token("/nonexistent/service-account.json")
            nothing
        catch err
            err
        end
        @test fallback isa Exception
        @test occursin("OpenSSL", sprint(showerror, fallback))

        model = AI.Model("gemini-2.5-pro", "Gemini 2.5 Pro", "google-vertex", "google",
                         "http://127.0.0.1:$(mock.port)";
                         compat=Dict{String,Any}("project" => "proj",
                                                 "location" => "us-central1"))
        opts = AI.StreamOptions(max_retries=0, env=Dict{String,String}(
            "GOOGLE_APPLICATION_CREDENTIALS" => "/nonexistent/service-account.json"))
        out = withenv("GOOGLE_VERTEX_ACCESS_TOKEN" => nothing) do
            collect(AI.stream_google_vertex(model,
                AI.LLMContext(AI.AbstractMessage[AI.UserMessage("hi")]), opts))
        end
        @test out[end] isa AI.ErrorEvent
        @test occursin("OpenSSL", out[end].error.error_message)
        @test isempty(mock.requests)
    finally
        AI._GOOGLE_ADC_HOOK[] = saved_hook
        stop_mock_server!(mock)
    end
end
