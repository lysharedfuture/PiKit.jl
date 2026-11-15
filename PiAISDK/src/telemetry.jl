const LOG_TAG = "ai_telemetry"

"""
    AI_TELEMETRY_SCHEMA

Serializable schema for the spans, events, and metrics emitted by `PiAISDK`
(`pi.ai.request`, `pi.ai.poll`). Metadata only; recording never validates
against it.
"""
const AI_TELEMETRY_SCHEMA = PiTelemetry.define_telemetry_schema(
    version = "1",
    spans = Dict{String,Any}(
        "pi.ai.request" => Dict{String,Any}(
            "attributes" => Dict{String,Any}(
                "provider" => Dict{String,Any}("required" => true),
                "api" => Dict{String,Any}("required" => true),
                "model" => Dict{String,Any}("required" => true),
                "reasoning" => Dict{String,Any}("required" => false)),
            "events" => ["pi.ai.first_chunk", "pi.ai.block"],
            "status" => "error only when stop reason is error; aborted stays ok"),
        "pi.ai.poll" => Dict{String,Any}(
            "attributes" => Dict{String,Any}(
                "provider" => Dict{String,Any}("required" => true),
                "api" => Dict{String,Any}("required" => true),
                "model" => Dict{String,Any}("required" => true))),
    ),
    metrics = Dict{String,Any}(
        "pi.ai.request.duration" => Dict{String,Any}("kind" => "histogram", "unit" => "ms"),
        "pi.ai.first_chunk.duration" => Dict{String,Any}("kind" => "histogram", "unit" => "ms"),
        "pi.ai.tokens" => Dict{String,Any}("kind" => "counter", "unit" => "token"),
        "pi.ai.cost" => Dict{String,Any}("kind" => "histogram", "unit" => "usd"),
    ),
)

_truncate_error(message, limit::Int = 500) =
    length(message) <= limit ? String(message) : first(message, limit)

function _record_metric(span, name::AbstractString, kind::Symbol, value::Real;
                        attributes = Dict{String,Any}())
    context = PiTelemetry.metrics_context(span)
    context === nothing && return nothing
    instrument = kind === :counter ?
        PiTelemetry.counter(context, name; attributes = attributes) :
        PiTelemetry.histogram(context, name; attributes = attributes)
    PiTelemetry.record!(instrument, value)
    return nothing
end

function _block_event!(span, kind::AbstractString, index::Int, chars::Int; tool = nothing)
    attributes = Dict{String,Any}("type" => kind, "index" => index, "chars" => chars)
    tool === nothing || (attributes["tool"] = tool)
    PiTelemetry.add_event!(span, "pi.ai.block"; attributes = attributes)
    return nothing
end

function _stream_with_telemetry(f::Function, model::Model, ctx::LLMContext,
                                opts::StreamOptions, parent)
    return AssistantMessageEventStream() do out
        PiTelemetry.start_span(parent, "pi.ai.request", span -> begin
            attributes = Dict{String,Any}("provider" => model.provider, "api" => model.api,
                                          "model" => model.id)
            opts.reasoning === nothing || (attributes["reasoning"] = String(opts.reasoning))
            PiTelemetry.set_attributes!(span, attributes)
            started = time_ns()
            first_chunk = false
            inner = f(model, ctx, opts)
            terminal = false
            for event in inner
                if !first_chunk
                    first_chunk = true
                    PiTelemetry.add_event!(span, "pi.ai.first_chunk")
                    _record_metric(span, "pi.ai.first_chunk.duration", :histogram,
                                   (time_ns() - started) / 1_000_000)
                end
                if event isa TextEndEvent
                    _block_event!(span, "text", event.content_index, length(event.content))
                elseif event isa ThinkingEndEvent
                    _block_event!(span, "thinking", event.content_index, length(event.content))
                elseif event isa ToolCallEndEvent
                    chars = length(json_write(event.tool_call.arguments))
                    _block_event!(span, "tool_call", event.content_index, chars;
                                  tool = event.tool_call.name)
                elseif event isa DoneEvent
                    terminal = true
                    message = event.message
                    usage = message.usage
                    attributes = Dict{String,Any}(
                        "stop" => String(event.reason),
                        "usage.input" => usage.input,
                        "usage.output" => usage.output,
                        "usage.cache_read" => usage.cache_read,
                        "usage.cache_write" => usage.cache_write,
                        "cost.total" => usage.cost.total,
                    )
                    message.response_id === nothing ||
                        (attributes["response.id"] = String(message.response_id))
                    PiTelemetry.set_attributes!(span, attributes)
                    duration = (time_ns() - started) / 1_000_000
                    _record_metric(span, "pi.ai.request.duration", :histogram, duration)
                    _record_metric(span, "pi.ai.tokens", :counter, usage.input;
                                   attributes = Dict{String,Any}("kind" => "input"))
                    _record_metric(span, "pi.ai.tokens", :counter, usage.output;
                                   attributes = Dict{String,Any}("kind" => "output"))
                    _record_metric(span, "pi.ai.cost", :histogram, usage.cost.total)
                    if event.reason == "error"
                        PiTelemetry.set_status!(span, :error;
                            error_name = "provider_error",
                            error_message = _truncate_error(something(message.error_message, "error")))
                    end
                elseif event isa ErrorEvent
                    terminal = true
                    duration = (time_ns() - started) / 1_000_000
                    _record_metric(span, "pi.ai.request.duration", :histogram, duration)
                    PiTelemetry.set_attributes!(span, Dict{String,Any}("stop" => "error"))
                    PiTelemetry.set_status!(span, :error; error_name = "provider_error",
                        error_message = _truncate_error(something(event.error.error_message,
                                                                  event.reason)))
                end
                push_event!(out, event)
            end
            terminal || PiTelemetry.set_status!(span, :error;
                error_name = "stream_incomplete", error_message = "stream ended without a terminal event")
            return nothing
        end)
    end
end

"""
    fetch_deferred(handle, opts; kwargs...)

Fetch a deferred provider response, recording a separate `pi.ai.poll` span when
`opts.telemetry` is set. A missing provider hook throws.
"""
function fetch_deferred(handle::DeferredHandle, opts::StreamOptions = StreamOptions(); kwargs...)
    fetch = provider_fetch_deferred(handle.provider)
    fetch === nothing &&
        throw(ArgumentError("provider $(handle.provider) does not support deferred fetch"))
    parent = opts.telemetry
    parent === nothing && return fetch(handle; kwargs...)
    return PiTelemetry.start_span(parent, "pi.ai.poll", span -> begin
        PiTelemetry.set_attributes!(span, Dict{String,Any}(
            "provider" => handle.provider, "api" => handle.api, "model" => handle.model_id))
        try
            value = fetch(handle; kwargs...)
            PiTelemetry.set_status!(span, :ok)
            return value
        catch err
            PiTelemetry.set_status!(span, :error; error_name = string(nameof(typeof(err))),
                                    error_message = _truncate_error(sprint(showerror, err)))
            rethrow()
        end
    end)
end
