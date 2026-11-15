using Test
using PiTelemetry

@testset "PiTelemetry" begin
    @testset "noop" begin
        value = start_span(NOOP_TELEMETRY_CONTEXT, "root", span -> begin
            set_attributes!(span, Dict("a" => 1))
            set_status!(span, :error; error_message = "ignored")
            add_event!(span, "event")
            return 42
        end)
        @test value == 42
        @test span_id(NoopTelemetrySpan()) == ""
        @test isempty(inject(NoopTelemetrySpan()))
    end

    @testset "in-memory spans" begin
        context = InMemoryTelemetryContext()
        child_id = start_span(context, "parent", parent -> begin
            set_attributes!(parent, Dict("provider" => "faux", "empty" => nothing))
            start_span(parent, "child", child -> begin
                child_id = span_id(child)
                @test trace_id(child) == trace_id(parent)
                @test isempty(find_traces(context))  # only settled spans are queryable
                set_status!(child, :ok)
                set_status!(child, :error; error_name = "E", error_message = "boom")
                add_event!(child, "pi.ai.first_chunk"; attributes = Dict("index" => 1))
                add_link!(child, SpanLink("trace-x", "span-y"))
                return :child_value
            end)
            parent
        end) isa Nothing || true
        traces = find_traces(context)
        @test length(traces) == 1
        trace = traces[1]
        @test length(trace.spans) == 2
        parent = [span for span in trace.spans if span.name == "parent"][1]
        child = [span for span in trace.spans if span.name == "child"][1]
        @test child.parent_id == parent.id
        @test child.status.status === :error
        @test child.status.error_message == "boom"
        @test child.events[1].name == "pi.ai.first_chunk"
        @test child.links[1].trace_id == "trace-x"
        @test !haskey(parent.attributes, "empty")
        @test get_trace(context, trace.trace_id) !== nothing

        error_span = try
            start_span(context, "throws", _ -> error("kaboom"))
        catch
            nothing
        end
        thrown = StoredSpan[]
        for trace in find_traces(context, TraceQuery(errors = true))
            append!(thrown, [span for span in trace.spans if span.name == "throws"])
        end
        @test length(thrown) == 1
        @test thrown[1].status.status === :error
        @test occursin("kaboom", thrown[1].status.error_message)

        close!(context)
        @test isempty(find_traces(context))
        @test isempty(find_metrics(context))
    end

    @testset "metrics" begin
        context = InMemoryTelemetryContext()
        c = counter(context, "pi.ai.tokens"; attributes = Dict("kind" => "input"))
        @test c === counter(context, "pi.ai.tokens"; attributes = Dict("kind" => "input"))
        record!(c, 3)
        record!(c, 4)
        records = find_metrics(context, MetricQuery(name = "pi.ai.tokens"))
        @test length(records) == 1
        @test records[1].count == 2
        @test records[1].sum == 7
        @test records[1].max == 4
        h = histogram(context, "pi.ai.request.duration")
        record!(h, 10)
        @test find_metrics(context, MetricQuery(name = "pi.ai.request.duration"))[1].count == 1
    end

    @testset "propagation" begin
        context = InMemoryTelemetryContext()
        carrier = start_span(context, "remote", span -> inject(span))
        extracted = extract(context, carrier)
        start_span(extracted, "local", span -> begin
            @test trace_id(span) == carrier["traceparent"][4:35]
            @test parent_id(span) == carrier["traceparent"][37:52]
        end)
        root = extract(context, Dict("other" => "value"))
        start_span(root, "rooted", span -> @test parent_id(span) === nothing)
        @test start_span(extract(context, "not-a-carrier"), "x", _ -> 1) == 1
    end

    @testset "render" begin
        spans = [
            StoredSpan("b", "t1", "a", "child", 10.0, 20.0, Dict("x" => 1),
                       [(name = "e", time_ms = 2.0, attributes = Dict{String,Any}())],
                       SpanLink[], SpanStatus(:ok)),
            StoredSpan("a", "t1", nothing, "root\nname", 0.0, 30.0, Dict{String,Any}(),
                       [], SpanLink[], SpanStatus(:error; error_message = "bad\tvalue")),
            StoredSpan("c", "t2", "missing", "orphan", 5.0, 6.0, Dict{String,Any}(),
                       [], [SpanLink("t9", "s9")], SpanStatus(:ok)),
            StoredSpan("a", "t1", nothing, "duplicate", 0.0, 1.0, Dict{String,Any}(),
                       [], SpanLink[], SpanStatus(:ok)),
        ]
        text = render_trace(spans)
        @test occursin("root\\u000Aname", text)
        @test occursin("child", text) && occursin("orphan", text)
        @test occursin("-> t9/s9", text)
        @test occursin("bad\\u0009value", text)
        @test !occursin("duplicate", text)
        @test findfirst("root", text) < findfirst("child", text)
    end

    @testset "schema" begin
        schema = define_telemetry_schema(version = "1", spans = Dict(
            "pi.ai.request" => Dict("attributes" => Dict(
                "provider" => Dict("required" => true),
                "model" => Dict("required" => true),
                "reasoning" => Dict("required" => false))),
        ), metrics = Dict("pi.ai.tokens" => Dict("kind" => "counter")))
        @test schema.version == "1"
        @test sort(span_required_attributes(schema, "pi.ai.request")) == ["model", "provider"]
        @test isempty(span_required_attributes(schema, "unknown"))
    end
end
