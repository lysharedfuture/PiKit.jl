const LOG_TAG = "ai_cache_warming"

"""Maximum streaming cache-warming age in milliseconds."""
const CACHE_WARMING_MAX_AGE_MS = 60 * 60_000
"""Maximum idle cache-warming age in milliseconds."""
const CACHE_WARMING_MAX_IDLE_AGE_MS = 30 * 60_000
"""Minimum expected savings in dollars for a refresh."""
const CACHE_WARMING_MINIMUM_EXPECTED_SAVINGS = 0.05
"""Continuation probability used for idle cache warming."""
const CACHE_WARMING_IDLE_CONTINUATION_PROBABILITY = 0.15

"""Refresh delay: 90% of the TTL, preserving at least ten seconds."""
function get_cache_warming_delay_ms(ttl_ms::Real)
    ttl_ms <= 10_000 && return nothing
    return max(1, floor(Int, min(ttl_ms * 0.9, ttl_ms - 10_000)))
end

"""Lifetime of the prompt-cache tier used by a request, in milliseconds."""
function get_prompt_cache_ttl_ms(model::Model, opts::Union{Nothing,StreamOptions}=nothing)
    retention = opts === nothing ? nothing : opts.cache_retention
    if retention === nothing
        value = opts === nothing ? get(ENV, "PI_CACHE_RETENTION", "") : get(opts.env, "PI_CACHE_RETENTION", "")
        retention = value == "long" ? "long" : "short"
    end
    retention = String(retention)
    retention == "none" && return nothing
    seconds = get(model.prompt_cache, retention, nothing)
    return seconds === nothing ? nothing : Int(seconds) * 1000
end

"""Whether replaying a request leaves its cache entry untouched."""
function is_cache_warming_replayable(model::Model, opts::Union{Nothing,StreamOptions}=nothing)
    (opts === nothing || opts.reasoning === nothing) && return true
    model.api == "anthropic-messages" || return true
    return get(model.compat, "forceAdaptiveThinking", false) === true
end

"""Options for a one-token cache refresh, preserving the request's context."""
function get_cache_warming_request_options(opts::StreamOptions; signal=nothing)
    return StreamOptions(;
        api_key=opts.api_key, auth_type=opts.auth_type, signal=signal,
        headers=copy(opts.headers), env=copy(opts.env), identity=copy(opts.identity),
        on_payload=opts.on_payload, on_response=opts.on_response,
        timeout_ms=opts.timeout_ms, max_retries=0, max_retry_delay_ms=opts.max_retry_delay_ms,
        temperature=opts.temperature, max_tokens=1, reasoning=opts.reasoning,
        thinking_budgets=copy(opts.thinking_budgets), session_id=opts.session_id,
        cache_retention=opts.cache_retention, sampling_params=copy(opts.sampling_params),
        on_provider_stream_event=opts.on_provider_stream_event, telemetry=opts.telemetry)
end

function _cache_price(model::Model; input=0, output=0, cache_read=0, cache_write=0)
    usage = Usage(input=input, output=output, cache_read=cache_read, cache_write=cache_write)
    apply_cost!(usage, model.cost)
    return usage.cost.total
end

"""Decide whether refreshing the cache entry of a request pays for itself."""
function evaluate_cache_warming(model::Model, prompt_tokens::Integer, phase::AbstractString)
    phase_string = String(phase)
    cache_hit = _cache_price(model; cache_read=prompt_tokens)
    cache_miss = model.cost.cache_write > 0 ?
        _cache_price(model; cache_write=prompt_tokens) :
        _cache_price(model; input=prompt_tokens)
    warm_cost = _cache_price(model; cache_read=prompt_tokens, output=1)
    miss_cost = max(0.0, cache_miss - cache_hit)
    continuation = phase_string == "idle" ? CACHE_WARMING_IDLE_CONTINUATION_PROBABILITY : 1.0
    available = prompt_tokens > 0 && (cache_hit > 0 || cache_miss > 0)
    savings = continuation * miss_cost - warm_cost
    return (phase=phase_string, warm_cost=warm_cost, miss_cost=miss_cost,
            continuation_probability=continuation, expected_savings=savings,
            economics_available=available,
            action=(savings >= CACHE_WARMING_MINIMUM_EXPECTED_SAVINGS ? "warm" : "stop"))
end
