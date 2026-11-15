using PiTelemetry

@testset "AI telemetry" begin
    AI.register_faux_provider!(responses = [AI.faux_text("secret text"), AI.faux_text("")])
    model = AI.find_model("faux/faux-1")
    @test model !== nothing
    message_context() = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage(""), AI.UserMessage("hi")])

    context = PiTelemetry.InMemoryTelemetryContext()
    PiTelemetry.start_span(context, "root", parent -> begin
        s = AI.stream(model, message_context(), AI.StreamOptions(telemetry = parent))
        collect(s)
    end)

    trace = PiTelemetry.find_traces(context)[1]
    request = [span for span in trace.spans if span.name == "pi.ai.request"][1]
    @test request.parent_id !== nothing
    @test request.status.status === :ok
    @test request.attributes["provider"] == "faux"
    @test request.attributes["api"] == "faux"
    @test request.attributes["model"] == "faux-1"
    @test request.attributes["stop"] == "stop"
    @test haskey(request.attributes, "usage.input")
    event_names = [event.name for event in request.events]
    @test "pi.ai.first_chunk" in event_names
    @test "pi.ai.block" in event_names
    block = [event for event in request.events if event.name == "pi.ai.block"][1]
    @test block.attributes["type"] == "text"
    @test block.attributes["chars"] == length("secret text")
    @test !occursin("secret", string(request.attributes, request.events))

    metrics = PiTelemetry.find_metrics(context)
    names = Set(record.name for record in metrics)
    @test "pi.ai.request.duration" in names
    @test "pi.ai.first_chunk.duration" in names
    @test "pi.ai.tokens" in names
    @test "pi.ai.cost" in names

    AI.set_responses!([AI.faux_tool_call("bash", Dict{String,Any}("command" => "echo secret"))])
    PiTelemetry.start_span(context, "tool-root", parent -> begin
        collect(AI.stream(model, message_context(), AI.StreamOptions(telemetry = parent)))
    end)
    tool_trace = PiTelemetry.find_traces(context)[2]
    tool_request = [span for span in tool_trace.spans if span.name == "pi.ai.request"][1]
    tool_block = [event for event in tool_request.events
                  if event.name == "pi.ai.block" && event.attributes["type"] == "tool_call"][1]
    @test tool_block.attributes["tool"] == "bash"
    @test tool_block.attributes["chars"] > 0
    @test !occursin("secret", string(tool_request.attributes, tool_request.events))

    AI.set_responses!(Any[])
    PiTelemetry.start_span(context, "error-root", parent -> begin
        collect(AI.stream(model, message_context(), AI.StreamOptions(telemetry = parent)))
    end)
    error_trace = [trace for trace in PiTelemetry.find_traces(context)
                   if any(span -> span.name == "pi.ai.request" && span.status.status === :error,
                          trace.spans)][1]
    failed = [span for span in error_trace.spans if span.name == "pi.ai.request"][1]
    @test failed.status.status === :error
    @test failed.status.error_name == "provider_error"
    @test failed.attributes["stop"] == "error"
    @test length(failed.status.error_message) <= 500

    hook(handle; kwargs...) = Dict{String,Any}("ok" => true)
    AI.register_provider!("telemetry-poll-test",
        (m, c, o) -> AI.AssistantMessageEventStream(out -> nothing);
        model = AI.Model("poll-1", "Poll", "telemetry-poll-test", "telemetry-poll-test", ""),
        id = "telemetry-poll-test",
        fetch_deferred = hook)
    handle = AI.DeferredHandle("telemetry-poll-test", "poll-1", "telemetry-poll-test", "resp-1")
    PiTelemetry.start_span(context, "poll-root", parent -> begin
        value = AI.fetch_deferred(handle, AI.StreamOptions(telemetry = parent))
        @test value["ok"] === true
    end)
    poll_trace = PiTelemetry.find_traces(context)[end]
    poll_span = [span for span in poll_trace.spans if span.name == "pi.ai.poll"][1]
    @test poll_span.attributes["provider"] == "telemetry-poll-test"
    @test poll_span.status.status === :ok

    # Without a parent span nothing is recorded and no global state is used.
    AI.set_responses!([AI.faux_text("plain")])
    collect(AI.stream(model, message_context()))
    @test length(PiTelemetry.find_traces(context)) == 4
end
