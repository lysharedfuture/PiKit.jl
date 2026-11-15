const LOG_TAG = "ai_registry"

"""
    PROVIDERS

Registry mapping an api name (for example `"openai-completions"`) to its
stream function `f(model, ctx, opts) -> AssistantMessageEventStream`.
Populate it with `register_provider!`.
"""
const PROVIDERS = Dict{String,Function}()
const PROVIDER_MODELS = Dict{String,Vector{Model}}()

"""
    ProviderSpec

Provider registration metadata: `id` (the `Model.provider` key), `api` (the
`Model.api` adapter), optional `base_url`, environment variable names per
credential kind, `auth` (`:api_key`, `:oauth` or `:none`), extra request
`headers`, and the catalog `models` served by this provider.
"""
struct ProviderSpec
    id::String
    api::String
    base_url::Union{Nothing,String}
    env::Dict{String,Vector{String}}
    auth::Symbol
    headers::Dict{String,String}
    models::Vector{Model}
    fetch_deferred::Union{Nothing,Function}
    cancel_deferred::Union{Nothing,Function}
end
ProviderSpec(id, api, base_url, env, auth, headers, models) =
    ProviderSpec(id, api, base_url, env, auth, headers, models, nothing, nothing)

"""
    PROVIDER_SPECS

Registry keyed by provider id (for example `"openai"` or `"azure"`). Multiple
provider ids may share one api adapter.
"""
const PROVIDER_SPECS = Dict{String,ProviderSpec}()

"""
    provider_spec(id) -> Union{ProviderSpec,Nothing}

Return the registration metadata for provider `id`, or `nothing`.
"""
provider_spec(id::AbstractString) = get(PROVIDER_SPECS, String(id), nothing)

"""Return the provider's `fetch_deferred` hook, or `nothing`."""
function provider_fetch_deferred(id::AbstractString)
    spec = provider_spec(id)
    return spec === nothing ? nothing : spec.fetch_deferred
end

"""Return the provider's `cancel_deferred` hook, or `nothing`."""
function provider_cancel_deferred(id::AbstractString)
    spec = provider_spec(id)
    return spec === nothing ? nothing : spec.cancel_deferred
end

"""
    register_provider!(api, f; model=nothing, models=Model[], id=nothing,
                       base_url=nothing, env=Dict(), auth=:api_key, headers=Dict())

Register the stream function `f(model, ctx, opts)` under the api name `api`.
When `model`/`models` are given they are also recorded as catalog entries for
that api. When `id` is given, a [`ProviderSpec`](@ref) is stored under that
provider id.

Registration is idempotent for the api and the catalog: re-registering the
same provider replaces its spec and never duplicates a `(provider, id)` model.

# Arguments
- `api`: api name used by `Model.api`.
- `f`: function returning an `AssistantMessageEventStream`.
- `model`, `models`: catalog entries registered alongside the api.
- `id`: provider id for the metadata record.
- `base_url`, `env`, `auth`, `headers`: provider metadata.
"""
function register_provider!(api::AbstractString, f::Function; model::Union{Nothing,Model}=nothing,
                            models::AbstractVector{Model}=Model[], id::Union{Nothing,AbstractString}=nothing,
                            base_url::Union{Nothing,AbstractString}=nothing,
                            env::AbstractDict=Dict{String,Vector{String}}(),
                            auth::Symbol=:api_key, headers::AbstractDict=Dict{String,String}(),
                            fetch_deferred::Union{Nothing,Function}=nothing,
                            cancel_deferred::Union{Nothing,Function}=nothing)
    api_name = String(api)
    PROVIDERS[api_name] = f
    registered = Model[]
    model !== nothing && push!(registered, model)
    append!(registered, models)
    catalog = get!(PROVIDER_MODELS, api_name, Model[])
    for m in registered
        idx = findfirst(x -> x.provider == m.provider && x.id == m.id, catalog)
        if idx === nothing
            push!(catalog, m)
        else
            catalog[idx] = m
        end
    end
    if id !== nothing
        PROVIDER_SPECS[String(id)] = ProviderSpec(
            String(id), api_name,
            base_url === nothing ? nothing : String(base_url),
            Dict{String,Vector{String}}(String(k) => String[String(x) for x in v] for (k, v) in env),
            auth,
            Dict{String,String}(String(k) => String(v) for (k, v) in headers),
            copy(registered), fetch_deferred, cancel_deferred,
        )
    end
    return nothing
end

"""
    provider_registered(api) -> Bool

Return `true` when a stream function is registered for the api name `api`.
"""
function provider_registered(api::AbstractString)
    return haskey(PROVIDERS, String(api))
end

function error_event_stream(model::Model, message::String; stop_reason="error")
    return AssistantMessageEventStream() do s
        msg = empty_assistant(model; stop_reason=stop_reason, error_message=message)
        push_event!(s, StartEvent(msg))
        push_event!(s, ErrorEvent(stop_reason, msg))
    end
end

"""
    stream(model, ctx, opts=StreamOptions()) -> AssistantMessageEventStream
    stream(model, ctx; kwargs...)

Start a streaming request for `ctx` against `model`, dispatching on
`model.api` through the `PROVIDERS` registry. An unknown api yields a stream
with a single `ErrorEvent`. The call returns immediately; iterate the stream
for events or call `result` for the final message.

# Arguments
- `model`: `Model` selecting api, provider, and endpoint.
- `ctx`: `LLMContext` holding the conversation.
- `opts`: `StreamOptions`; keyword form builds them.
- `kwargs...`: forwarded to the `StreamOptions` constructor.

# Example
```julia
register_faux_provider!(responses=["Hello from faux"])
model = Model("faux-1", "Faux Model", "faux", "faux", "http://faux.invalid")
ctx = LLMContext(AbstractMessage[SystemMessage(""), UserMessage("hi")])
final = result(stream(model, ctx))  # stop_reason == "stop"
```
"""
function stream(model::Model, ctx::LLMContext, opts::StreamOptions)
    if model.type != "chat"
        return error_event_stream(model,
            "stream does not support model type $(model.type); use generate_image or classify")
    end
    f = get(PROVIDERS, model.api, nothing)
    if f === nothing
        return error_event_stream(model, "Unknown provider api: $(model.api)")
    end
    opts.telemetry === nothing && return f(model, ctx, opts)
    return _stream_with_telemetry(f, model, ctx, opts, opts.telemetry)
end

stream(model::Model, ctx::LLMContext; kwargs...) = stream(model, ctx, StreamOptions(; kwargs...))
