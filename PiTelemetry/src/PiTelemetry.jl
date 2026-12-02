module PiTelemetry

export TelemetryContext, TelemetrySpan, SpanOptions, SpanLink, SpanStatus, StoredSpan,
       StoredTrace, TraceQuery, MetricQuery, MetricRecord,
       NOOP_TELEMETRY_CONTEXT, NoopTelemetryContext, InMemoryTelemetryContext,
       NoopTelemetrySpan, MemoryTelemetrySpan, ExtractedTelemetryContext,
       start_span, set_attributes!, add_event!, add_link!, set_status!,
       span_id, trace_id, parent_id, metrics_context, telemetry_now, close!,
       counter, up_down_counter, histogram, record!, find_metrics,
       inject, extract, find_traces, get_trace, render_trace,
       TelemetrySchema, define_telemetry_schema, span_required_attributes

abstract type TelemetryContext end
abstract type TelemetrySpan end

const _TELEMETRY_CLOCK_TOLERANCE_MS = 10.0
const _telemetry_clock_anchor = Ref{Float64}(time() * 1000.0 - time_ns() / 1.0e6)

"""
    telemetry_now() -> Float64

Wall-clock milliseconds since the epoch, from a monotonic clock anchored to
the wall clock at microsecond resolution.
"""
function telemetry_now()
    clock = time_ns() / 1.0e6
    wall = time() * 1000.0
    anchor = _telemetry_clock_anchor[]
    if abs(anchor + clock - wall) > _TELEMETRY_CLOCK_TOLERANCE_MS
        anchor = wall - clock
        _telemetry_clock_anchor[] = anchor
    end
    return round((anchor + clock) * 1000.0) / 1000.0
end

"""
    SpanLink(trace_id, span_id; attributes=Dict())

Causal link to a span in another trace. Links do not change parentage.
"""
struct SpanLink
    trace_id::String
    span_id::String
    attributes::Dict{String,Any}
end
SpanLink(trace::AbstractString, span::AbstractString; attributes = Dict{String,Any}()) =
    SpanLink(String(trace), String(span), Dict{String,Any}(String(k) => v for (k, v) in attributes))

"""
    SpanStatus(status; error_name=nothing, error_message=nothing)

Settled status of a span: `:ok` or `:error`.
"""
struct SpanStatus
    status::Symbol
    error_name::Union{Nothing,String}
    error_message::Union{Nothing,String}
end
SpanStatus(status::Symbol; error_name = nothing, error_message = nothing) =
    SpanStatus(status, error_name === nothing ? nothing : String(error_name),
               error_message === nothing ? nothing : String(error_message))

"""
    SpanOptions(name; attributes=Dict(), links=SpanLink[])

Options for [`start_span`](@ref).
"""
struct SpanOptions
    name::String
    attributes::Dict{String,Any}
    links::Vector{SpanLink}
end
SpanOptions(name::AbstractString; attributes = Dict{String,Any}(), links = SpanLink[]) =
    SpanOptions(String(name), Dict{String,Any}(String(k) => v for (k, v) in attributes),
                SpanLink[link for link in links])

"""
    StoredSpan

Finished span snapshot. Times are milliseconds at microsecond resolution; event
times are relative to the span start.
"""
struct StoredSpan
    id::String
    trace_id::String
    parent_id::Union{Nothing,String}
    name::String
    started_ms::Float64
    ended_ms::Float64
    attributes::Dict{String,Any}
    events::Vector{NamedTuple{(:name, :time_ms, :attributes),Tuple{String,Float64,Dict{String,Any}}}}
    links::Vector{SpanLink}
    status::SpanStatus
end

struct StoredTrace
    trace_id::String
    spans::Vector{StoredSpan}
end

"""
    TraceQuery(; name=nothing, attributes=Dict(), errors=false, start_min=nothing,
               start_max=nothing, limit=20, cursor=nothing)

Filter for [`find_traces`](@ref). Filters match the earliest span of a trace.
"""
struct TraceQuery
    name::Union{Nothing,String}
    attributes::Dict{String,Any}
    errors::Bool
    start_min::Union{Nothing,Float64}
    start_max::Union{Nothing,Float64}
    limit::Int
    cursor::Union{Nothing,String}
end
function TraceQuery(; name = nothing, attributes = Dict{String,Any}(), errors::Bool = false,
                    start_min = nothing, start_max = nothing, limit::Int = 20, cursor = nothing)
    limit > 0 || throw(ArgumentError("limit must be positive"))
    return TraceQuery(name === nothing ? nothing : String(name),
                      Dict{String,Any}(String(k) => v for (k, v) in attributes), errors,
                      start_min === nothing ? nothing : Float64(start_min),
                      start_max === nothing ? nothing : Float64(start_max), limit,
                      cursor === nothing ? nothing : String(cursor))
end

"""
    MetricQuery(; name, start_min=nothing, start_max=nothing, attributes=Dict())

Filter for [`find_metrics`](@ref).
"""
struct MetricQuery
    name::Union{Nothing,String}
    start_min::Union{Nothing,Float64}
    start_max::Union{Nothing,Float64}
    attributes::Dict{String,Any}
end
function MetricQuery(; name = nothing, start_min = nothing, start_max = nothing,
                     attributes = Dict{String,Any}())
    return MetricQuery(name === nothing ? nothing : String(name),
                       start_min === nothing ? nothing : Float64(start_min),
                       start_max === nothing ? nothing : Float64(start_max),
                       Dict{String,Any}(String(k) => v for (k, v) in attributes))
end

struct MetricRecord
    name::String
    kind::Symbol
    attributes::Dict{String,Any}
    count::Int
    sum::Float64
    min::Union{Nothing,Float64}
    max::Union{Nothing,Float64}
    first_ms::Float64
    last_ms::Float64
end

# ---------------------------------------------------------------------------
# IDs

const _ID_LOCK = ReentrantLock()
const _ID_COUNTER = Ref{UInt64}(0)

function _new_id()
    value = lock(_ID_LOCK) do
        _ID_COUNTER[] += 1
        return _ID_COUNTER[]
    end
    return string(hash((time_ns(), value)), base = 16, pad = 16)
end

span_id(span::TelemetrySpan) = throw(MethodError(span_id, (span,)))
trace_id(span::TelemetrySpan) = throw(MethodError(trace_id, (span,)))
parent_id(span::TelemetrySpan) = throw(MethodError(parent_id, (span,)))

# ---------------------------------------------------------------------------
# NOOP

"""
    NoopTelemetryContext()

Telemetry context that records nothing. All span operations are no-ops.
"""
struct NoopTelemetryContext <: TelemetryContext end

struct NoopTelemetrySpan <: TelemetrySpan end

"""
    NOOP_TELEMETRY_CONTEXT

Shared disabled context; safe at every call site.
"""
const NOOP_TELEMETRY_CONTEXT = NoopTelemetryContext()

span_id(::NoopTelemetrySpan) = ""
trace_id(::NoopTelemetrySpan) = ""
parent_id(::NoopTelemetrySpan) = nothing
metrics_context(::NoopTelemetrySpan) = nothing
set_attributes!(::NoopTelemetrySpan, _) = nothing
add_event!(::NoopTelemetrySpan, _; attributes = Dict{String,Any}()) = nothing
add_link!(::NoopTelemetrySpan, _) = nothing
set_status!(::NoopTelemetrySpan, _; error_name = nothing, error_message = nothing) = nothing

function start_span(context::NoopTelemetryContext, options::SpanOptions, callback::Function)
    return callback(NoopTelemetrySpan())
end
function start_span(span::NoopTelemetrySpan, options::SpanOptions, callback::Function)
    return callback(NoopTelemetrySpan())
end

# ---------------------------------------------------------------------------
# In-memory implementation

"""
    InMemoryTelemetryContext(; max_spans=10_000)

Process-local reference context. Stores finished spans and metric aggregates;
nothing is persisted to disk. `close!` releases the storage.
"""
mutable struct InMemoryTelemetryContext <: TelemetryContext
    spans::Vector{StoredSpan}
    instruments::Dict{String,Any}
    closed::Bool
    max_spans::Int
    lock::ReentrantLock
end
InMemoryTelemetryContext(; max_spans::Int = 10_000) =
    InMemoryTelemetryContext(StoredSpan[], Dict{String,Any}(), false, max_spans, ReentrantLock())

function close!(context::InMemoryTelemetryContext)
    lock(context.lock) do
        context.closed = true
        empty!(context.spans)
        empty!(context.instruments)
    end
    return nothing
end

function _record!(context::InMemoryTelemetryContext, span::StoredSpan)
    lock(context.lock) do
        context.closed && return nothing
        push!(context.spans, span)
        if length(context.spans) > context.max_spans
            deleteat!(context.spans, 1)
        end
    end
    return nothing
end

mutable struct MemoryTelemetrySpan <: TelemetrySpan
    context::InMemoryTelemetryContext
    id::String
    trace::String
    parent::Union{Nothing,String}
    name::String
    started::Float64
    attributes::Dict{String,Any}
    events::Vector{NamedTuple{(:name, :time_ms, :attributes),Tuple{String,Float64,Dict{String,Any}}}}
    links::Vector{SpanLink}
    status::Symbol
    error_name::Union{Nothing,String}
    error_message::Union{Nothing,String}
    settled::Bool
end

span_id(span::MemoryTelemetrySpan) = span.id
trace_id(span::MemoryTelemetrySpan) = span.trace
parent_id(span::MemoryTelemetrySpan) = span.parent
metrics_context(span::MemoryTelemetrySpan) = span.context

function set_attributes!(span::MemoryTelemetrySpan, attributes)
    span.settled && return nothing
    for (key, value) in attributes
        value === nothing && continue
        span.attributes[String(key)] = value
    end
    return nothing
end

function add_event!(span::MemoryTelemetrySpan, name::AbstractString;
                    attributes = Dict{String,Any}())
    span.settled && return nothing
    push!(span.events, (name = String(name), time_ms = telemetry_now() - span.started,
                        attributes = Dict{String,Any}(String(k) => v for (k, v) in attributes)))
    return nothing
end

function add_link!(span::MemoryTelemetrySpan, link::SpanLink)
    span.settled && return nothing
    push!(span.links, link)
    return nothing
end

function set_status!(span::MemoryTelemetrySpan, status::Symbol;
                     error_name = nothing, error_message = nothing)
    span.settled && return nothing
    status in (:ok, :error) || throw(ArgumentError("status must be :ok or :error"))
    span.status = status
    span.error_name = error_name === nothing ? nothing : String(error_name)
    span.error_message = error_message === nothing ? nothing : String(error_message)
    return nothing
end

function _settle!(span::MemoryTelemetrySpan)
    span.settled && return nothing
    span.settled = true
    ended = telemetry_now()
    stored = StoredSpan(span.id, span.trace, span.parent, span.name, span.started, ended,
                        copy(span.attributes), copy(span.events), copy(span.links),
                        SpanStatus(span.status; error_name = span.error_name,
                                   error_message = span.error_message))
    _record!(span.context, stored)
    return nothing
end

function _run_span(context::InMemoryTelemetryContext, options::SpanOptions, callback::Function;
                   parent = nothing, trace = nothing)
    context.closed && return callback(NoopTelemetrySpan())
    trace_id = trace === nothing ? _new_id() * _new_id() : trace
    span = MemoryTelemetrySpan(context, _new_id(), trace_id, parent, options.name,
                               telemetry_now(), copy(options.attributes),
                               NamedTuple{(:name, :time_ms, :attributes),Tuple{String,Float64,Dict{String,Any}}}[],
                               copy(options.links), :ok, nothing, nothing, false)
    try
        value = callback(span)
        if value isa Task
            value = fetch(value)
        end
        return value
    catch err
        span.settled || begin
            span.status = :error
            span.error_name = string(nameof(typeof(err)))
            span.error_message = sprint(showerror, err)
        end
        rethrow()
    finally
        _settle!(span)
    end
end

"""
    start_span(context_or_parent, options_or_name, callback; attributes=Dict(), links=SpanLink[])

Run `callback` inside a new span. The callback is called exactly once; the span
settles after it returns or throws, and child spans are started from the span
passed to the callback. With noop telemetry the callback still runs and nothing
is recorded.
"""
function start_span(context::InMemoryTelemetryContext, options::SpanOptions, callback::Function)
    return _run_span(context, options, callback)
end

function start_span(parent::MemoryTelemetrySpan, options::SpanOptions, callback::Function)
    return _run_span(parent.context, options, callback; parent = parent.id, trace = parent.trace)
end

start_span(context::TelemetryContext, name::AbstractString, callback::Function;
           attributes = Dict{String,Any}(), links = SpanLink[]) =
    start_span(context, SpanOptions(name; attributes = attributes, links = links), callback)
start_span(parent::TelemetrySpan, name::AbstractString, callback::Function;
           attributes = Dict{String,Any}(), links = SpanLink[]) =
    start_span(parent, SpanOptions(name; attributes = attributes, links = links), callback)

struct MetricInstrument
    context::InMemoryTelemetryContext
    key::String
    name::String
    kind::Symbol
    attributes::Dict{String,Any}
    count::Base.RefValue{Int}
    sum::Base.RefValue{Float64}
    minimum::Base.RefValue{Float64}
    maximum::Base.RefValue{Float64}
    first_ms::Base.RefValue{Float64}
    last_ms::Base.RefValue{Float64}
end

# ---------------------------------------------------------------------------
# Metrics

function _metric_key(name, kind, attributes)
    pairs = sort!(["$(k)=$(repr(v))" for (k, v) in attributes])
    return string(kind, "|", name, "|", join(pairs, ","))
end

function _instrument(context::InMemoryTelemetryContext, name::AbstractString, kind::Symbol,
                     attributes)
    attributes = Dict{String,Any}(String(k) => v for (k, v) in attributes)
    key = _metric_key(name, kind, attributes)
    return lock(context.lock) do
        get!(context.instruments, key) do
            now = telemetry_now()
            MetricInstrument(context, key, String(name), kind, attributes,
                             Ref(0), Ref(0.0), Ref(Inf), Ref(-Inf), Ref(now), Ref(now))
        end
    end
end

"""
    counter(context, name; attributes=Dict()) -> MetricInstrument
    up_down_counter(context, name; attributes=Dict()) -> MetricInstrument
    histogram(context, name; attributes=Dict()) -> MetricInstrument

Create or reuse a metric instrument for the same name, kind, and attributes.
"""
counter(context::InMemoryTelemetryContext, name::AbstractString; attributes = Dict{String,Any}()) =
    _instrument(context, name, :counter, attributes)
"""
    up_down_counter(context, name; attributes=Dict()) -> MetricInstrument

Create or reuse an up-down counter for the same name and attributes.
"""
up_down_counter(context::InMemoryTelemetryContext, name::AbstractString; attributes = Dict{String,Any}()) =
    _instrument(context, name, :up_down_counter, attributes)
"""
    histogram(context, name; attributes=Dict()) -> MetricInstrument

Create or reuse a histogram for the same name and attributes.
"""
histogram(context::InMemoryTelemetryContext, name::AbstractString; attributes = Dict{String,Any}()) =
    _instrument(context, name, :histogram, attributes)

function record!(instrument::MetricInstrument, value::Real = 1)
    lock(instrument.context.lock) do
        instrument.context.closed && return nothing
        instrument.count[] += 1
        instrument.sum[] += Float64(value)
        instrument.minimum[] = min(instrument.minimum[], Float64(value))
        instrument.maximum[] = max(instrument.maximum[], Float64(value))
        instrument.last_ms[] = telemetry_now()
    end
    return nothing
end

"""
    find_metrics(context, query = MetricQuery()) -> Vector{MetricRecord}

Return aggregated metric records matching `query`.
"""
function find_metrics(context::InMemoryTelemetryContext, query::MetricQuery = MetricQuery())
    return lock(context.lock) do
        context.closed && return MetricRecord[]
        out = MetricRecord[]
        for instrument in values(context.instruments)
            query.name !== nothing && instrument.name != query.name && continue
            all(haskey(instrument.attributes, k) && instrument.attributes[k] == v
                for (k, v) in query.attributes) || continue
            query.start_min !== nothing && instrument.last_ms[] < query.start_min && continue
            query.start_max !== nothing && instrument.first_ms[] > query.start_max && continue
            push!(out, MetricRecord(instrument.name, instrument.kind, copy(instrument.attributes),
                                    instrument.count[], instrument.sum[],
                                    isfinite(instrument.minimum[]) ? instrument.minimum[] : nothing,
                                    isfinite(instrument.maximum[]) ? instrument.maximum[] : nothing,
                                    instrument.first_ms[], instrument.last_ms[]))
        end
        sort!(out; by = record -> (record.name, record.kind))
        return out
    end
end

# ---------------------------------------------------------------------------
# Propagation

"""
    ExtractedTelemetryContext

Remote parent extracted from a carrier. Starting a span on it keeps the remote
trace id and records the remote span as parent.
"""
struct ExtractedTelemetryContext <: TelemetryContext
    context::Union{Nothing,InMemoryTelemetryContext}
    trace_id::Union{Nothing,String}
    parent_id::Union{Nothing,String}
end

function start_span(extracted::ExtractedTelemetryContext, options::SpanOptions, callback::Function)
    extracted.context === nothing && return callback(NoopTelemetrySpan())
    return _run_span(extracted.context, options, callback;
                     parent = extracted.parent_id, trace = extracted.trace_id)
end

"""
    inject(span) -> Dict{String,String}

Inject a JSON-safe W3C `traceparent` carrier for `span`.
"""
function inject(span::MemoryTelemetrySpan)
    return Dict{String,String}("traceparent" => "00-" * span.trace * "-" * span.id * "-01")
end
inject(::NoopTelemetrySpan) = Dict{String,String}()

"""
    extract(context, carrier) -> ExtractedTelemetryContext

Extract a remote parent. Unknown or malformed carriers fall back to a new root.
"""
function extract(context::InMemoryTelemetryContext, carrier)
    carrier isa AbstractDict || return ExtractedTelemetryContext(context, nothing, nothing)
    value = get(carrier, "traceparent", nothing)
    value isa AbstractString || return ExtractedTelemetryContext(context, nothing, nothing)
    m = match(r"^[0-9a-f]{2}-([0-9a-f]{32})-([0-9a-f]{16})-[0-9a-f]{2}$", value)
    m === nothing && return ExtractedTelemetryContext(context, nothing, nothing)
    return ExtractedTelemetryContext(context, m.captures[1], m.captures[2])
end
extract(::NoopTelemetryContext, _) = ExtractedTelemetryContext(nothing, nothing, nothing)

# ---------------------------------------------------------------------------
# Queries

function _trace_groups(context::InMemoryTelemetryContext)
    groups = Dict{String,Vector{StoredSpan}}()
    order = String[]
    for span in context.spans
        if !haskey(groups, span.trace_id)
            groups[span.trace_id] = StoredSpan[]
            push!(order, span.trace_id)
        end
        push!(groups[span.trace_id], span)
    end
    for spans in values(groups)
        sort!(spans; by = span -> (span.started_ms, span.id))
    end
    return groups, order
end

function find_traces(context::InMemoryTelemetryContext, query::TraceQuery = TraceQuery())
    groups, order = lock(context.lock) do
        context.closed && return Dict{String,Vector{StoredSpan}}(), String[]
        _trace_groups(context)
    end
    out = StoredTrace[]
    for trace_id in order
        spans = groups[trace_id]
        isempty(spans) && continue
        earliest = spans[1]
        query.name !== nothing && earliest.name != query.name && continue
        all(haskey(earliest.attributes, k) && earliest.attributes[k] == v
            for (k, v) in query.attributes) || continue
        query.start_min !== nothing && earliest.started_ms < query.start_min && continue
        query.start_max !== nothing && earliest.started_ms > query.start_max && continue
        if query.errors
            any(span -> span.status.status === :error, spans) || continue
        end
        push!(out, StoredTrace(trace_id, spans))
    end
    start = query.cursor === nothing ? 1 : something(tryparse(Int, query.cursor), 0) + 1
    start >= 1 || (start = 1)
    last_index = min(length(out), start + query.limit - 1)
    return start > length(out) ? StoredTrace[] : out[start:last_index]
end

function get_trace(context::InMemoryTelemetryContext, trace_id::AbstractString)
    groups, _ = lock(context.lock) do
        context.closed && return Dict{String,Vector{StoredSpan}}(), String[]
        _trace_groups(context)
    end
    spans = get(groups, String(trace_id), nothing)
    return spans === nothing ? nothing : StoredTrace(String(trace_id), spans)
end

# ---------------------------------------------------------------------------
# Rendering

function _escape_text(text::AbstractString)
    output = IOBuffer()
    for character in text
        code = Int(character)
        if code < 0x20 || (0x7f <= code <= 0x9f)
            print(output, "\\u", uppercase(string(code, base = 16, pad = 4)))
        else
            print(output, character)
        end
    end
    return String(take!(output))
end

_json_render(value) = value isa AbstractString ? repr(String(value)) : string(value)

function _attribute_text(attributes)
    isempty(attributes) && return ""
    parts = sort!(["$(k)=$(_json_render(v))" for (k, v) in attributes])
    return join(parts, " ")
end

function _duration_text(started_ms, ended_ms)
    microseconds = (ended_ms - started_ms) * 1000
    return string(round(microseconds; digits = 3), "ms")
end

"""
    render_trace(spans) -> String
    render_trace(io, spans)

Render stored spans as a forest sorted by start time. Spans whose parent is not
in the input become roots; duplicate ids are dropped. Links are shown but never
followed, and the store is never queried.
"""
function render_trace(io::IO, spans::AbstractVector{StoredSpan})
    unique_spans = StoredSpan[]
    seen = Set{String}()
    for span in spans
        span.id in seen && continue
        push!(seen, span.id)
        push!(unique_spans, span)
    end
    sort!(unique_spans; by = span -> (span.started_ms, span.id))
    by_trace = Dict{String,Vector{StoredSpan}}()
    for span in unique_spans
        push!(get!(by_trace, span.trace_id, StoredSpan[]), span)
    end
    ids = Set(span.id for span in unique_spans)
    for trace_id in sort(collect(keys(by_trace)))
        trace_spans = by_trace[trace_id]
        children = Dict{String,Vector{StoredSpan}}()
        roots = StoredSpan[]
        for span in trace_spans
            parent = span.parent_id
            if parent === nothing || !(parent in ids)
                push!(roots, span)
            else
                push!(get!(children, parent, StoredSpan[]), span)
            end
        end
        function emit(span, depth)
            prefix = "  "^depth
            attributes = _attribute_text(span.attributes)
            line = string(prefix, _escape_text(span.name))
            isempty(attributes) || (line *= " " * attributes)
            line *= " " * _duration_text(span.started_ms, span.ended_ms)
            if span.status.status === :error
                message = span.status.error_message === nothing ? "error" : span.status.error_message
                line *= " [error: " * _escape_text(message) * "]"
            end
            println(io, line)
            for event in span.events
                event_attributes = _attribute_text(event.attributes)
                event_line = string("  "^(depth + 1), "@ ", round(event.time_ms; digits = 3), "ms ",
                                    _escape_text(event.name))
                isempty(event_attributes) || (event_line *= " " * event_attributes)
                println(io, event_line)
            end
            for link in span.links
                println(io, "  "^(depth + 1), "-> ", link.trace_id, "/", link.span_id,
                        isempty(link.attributes) ? "" : " " * _attribute_text(link.attributes))
            end
            for child in get(children, span.id, StoredSpan[])
                emit(child, depth + 1)
            end
        end
        for root in roots
            emit(root, 0)
        end
    end
    return nothing
end

render_trace(spans::AbstractVector{StoredSpan}) =
    sprint(io -> render_trace(io, spans))

# ---------------------------------------------------------------------------
# Schemas (serializable metadata; runtime validation is an extension)

"""
    TelemetrySchema(version, spans, metrics)

Serializable telemetry schema. `spans` maps span names to start/end attribute
declarations and events; `metrics` maps metric names to kind/unit metadata.
"""
struct TelemetrySchema
    version::String
    spans::Dict{String,Any}
    metrics::Dict{String,Any}
end

"""
    define_telemetry_schema(; version="1", spans=Dict(), metrics=Dict())

Build a schema value that can be serialized with JSON. It is metadata only; no
runtime validation happens unless a caller opts into
[`span_required_attributes`](@ref).
"""
define_telemetry_schema(; version = "1", spans = Dict{String,Any}(), metrics = Dict{String,Any}()) =
    TelemetrySchema(String(version), Dict{String,Any}(String(k) => v for (k, v) in spans),
                    Dict{String,Any}(String(k) => v for (k, v) in metrics))

"""
    span_required_attributes(schema, span_name) -> Vector{String}

Julia-only development/test helper: names of required start attributes declared
for `span_name`. Production recording never calls this.
"""
function span_required_attributes(schema::TelemetrySchema, span_name::AbstractString)
    definition = get(schema.spans, String(span_name), nothing)
    definition isa AbstractDict || return String[]
    attributes = get(definition, "attributes", nothing)
    attributes isa AbstractDict || return String[]
    return String[String(name) for (name, spec) in attributes
                  if spec isa AbstractDict && get(spec, "required", false) === true]
end


# Documented exported bindings that have no docstring on their definition.

@doc "Abstract telemetry context. Use `NOOP_TELEMETRY_CONTEXT` or `InMemoryTelemetryContext`." TelemetryContext
@doc "Abstract span handed to a `start_span` callback." TelemetrySpan
@doc "No-op span used by the disabled context." NoopTelemetrySpan
@doc "In-memory span; operations after the span settled are ignored." MemoryTelemetrySpan
@doc "Finished trace as returned by `find_traces` and `get_trace`." StoredTrace
@doc "Aggregated metric record returned by `find_metrics`." MetricRecord
@doc "Merge attributes; later values win and `nothing` values are ignored." set_attributes!
@doc "Append an event to an open span." add_event!
@doc "Record a link to another trace's span." add_link!
@doc "Set the final status; the last call before the span settles wins." set_status!
@doc "Span id of a live span." span_id
@doc "Trace id of a live span." trace_id
@doc "Parent span id of a live span, if any." parent_id
@doc "In-memory metric context attached to a span, or `nothing` for noop spans." metrics_context
@doc "Release an in-memory context's spans and metrics." close!
@doc "Record one value on a metric instrument." record!
@doc "List finished traces matching a query." find_traces
@doc "Return one finished trace by id, or `nothing`." get_trace

end # module PiTelemetry
