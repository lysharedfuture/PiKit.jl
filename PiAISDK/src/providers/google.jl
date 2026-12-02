const LOG_TAG = "ai_provider_google"

const GOOGLE_CLOUD_SCOPES = ["https://www.googleapis.com/auth/cloud-platform"]

"""
    google_adc_supported() -> Bool

Return `true` when a package extension can mint Google service-account access
tokens. `PiAIOpenSSLExt` installs the hook in its `__init__`.
"""
google_adc_supported() = _GOOGLE_ADC_HOOK[] !== nothing

const _GOOGLE_ADC_HOOK = Ref{Union{Nothing,Function}}(nothing)

"""
    service_account_token(path; scopes=GOOGLE_CLOUD_SCOPES) -> String

Exchange the service-account JSON at `path` for an OAuth access token. The
core package cannot sign the JWT, so this throws until `PiAIOpenSSLExt`
registers its OpenSSL-backed implementation.
"""
function service_account_token(path::AbstractString; scopes=GOOGLE_CLOUD_SCOPES)
    hook = _GOOGLE_ADC_HOOK[]
    hook === nothing && throw(ErrorException(
        "Google service-account credentials require the OpenSSL extension: " *
        "run `import Pkg; Pkg.add(\"OpenSSL\")` and restart Julia"))
    return hook(String(path); scopes=scopes)
end

function _google_env_value(opts::StreamOptions, names)
    for name in names
        v = get(opts.env, name, nothing)
        v isa AbstractString && !isempty(strip(v)) && return strip(String(v))
        v = get(ENV, name, nothing)
        v isa AbstractString && !isempty(strip(v)) && return strip(String(v))
    end
    return nothing
end

function _google_api_key(model::Model, opts::StreamOptions)
    key = opts.api_key
    key isa AbstractString && !isempty(strip(key)) && return strip(String(key))
    return _google_env_value(opts, ["GEMINI_API_KEY", "GOOGLE_API_KEY"])
end

function _google_vertex_project(model::Model, opts::StreamOptions)
    for key in ("project", "projectId", "gcpProject")
        v = get(model.compat, key, nothing)
        v isa AbstractString && !isempty(strip(v)) && return strip(String(v))
    end
    return _google_env_value(opts, ["GOOGLE_CLOUD_PROJECT", "GCLOUD_PROJECT"])
end

function _google_vertex_location(model::Model, opts::StreamOptions)
    for key in ("location", "region", "gcpLocation")
        v = get(model.compat, key, nothing)
        v isa AbstractString && !isempty(strip(v)) && return strip(String(v))
    end
    return _google_env_value(opts, ["GOOGLE_CLOUD_LOCATION"])
end

function _google_service_account_path(model::Model, opts::StreamOptions)
    for key in ("serviceAccountFile", "credentialsFile", "googleApplicationCredentials")
        v = get(model.compat, key, nothing)
        v isa AbstractString && !isempty(strip(v)) && return strip(String(v))
    end
    return _google_env_value(opts, ["GOOGLE_APPLICATION_CREDENTIALS"])
end

function _google_vertex_auth(model::Model, opts::StreamOptions)
    token = opts.api_key
    token isa AbstractString && !isempty(strip(token)) && return (:token, strip(String(token)))
    token = _google_env_value(opts, ["GOOGLE_VERTEX_ACCESS_TOKEN"])
    token === nothing || return (:token, token)
    path = _google_service_account_path(model, opts)
    if path === nothing
        return (:error, "Vertex AI requires a Bearer access token: pass api_key or set " *
                        "GOOGLE_VERTEX_ACCESS_TOKEN (or configure GOOGLE_APPLICATION_CREDENTIALS " *
                        "with the OpenSSL extension installed)")
    end
    if !google_adc_supported()
        return (:error, "Vertex AI service-account credentials require the OpenSSL extension: " *
                        "run `import Pkg; Pkg.add(\"OpenSSL\")` and restart Julia")
    end
    minted = try
        strip(service_account_token(path; scopes=GOOGLE_CLOUD_SCOPES))
    catch err
        @error "google service-account token exchange failed" _group=LOG_TAG path=path exception=(err, catch_backtrace())
        return (:error, "Unable to obtain a Google service-account access token: $(sprint(showerror, err))")
    end
    isempty(minted) && return (:error, "Google service-account token exchange returned an empty access token")
    return (:token, minted)
end

function _google_generative_url(model::Model)
    base = strip(model.base_url)
    isempty(base) && (base = "https://generativelanguage.googleapis.com/v1beta")
    base = rstrip(base, '/')
    occursin(":streamGenerateContent", base) && return base
    endswith(base, "/models") && return base * "/" * model.id * ":streamGenerateContent?alt=sse"
    return base * "/models/" * model.id * ":streamGenerateContent?alt=sse"
end

function _google_vertex_url(model::Model, project::AbstractString, location::AbstractString)
    base = strip(model.base_url)
    isempty(base) && (base = "https://{location}-aiplatform.googleapis.com/v1")
    templated = occursin("{location}", base) || occursin("{project}", base)
    base = replace(base, "{location}" => location, "{project}" => project)
    if templated && occursin("-aiplatform.googleapis.com", base) &&
       !occursin(r"/v[0-9]+(?:beta[0-9]*)?(?:/|$)", base)
        base *= "/v1"
    end
    base = rstrip(base, '/')
    if occursin(":streamGenerateContent", base)
        return occursin("?", base) ? base : base * "?alt=sse"
    end
    tail = "/publishers/google/models/" * model.id * ":streamGenerateContent?alt=sse"
    occursin("/projects/", base) && return base * tail
    return base * "/projects/" * project * "/locations/" * location * tail
end

function _google_requires_tool_call_id(model::Model)
    id = lowercase(model.id)
    startswith(id, "claude-") && return true
    startswith(id, "gpt-oss-") && return true
    m = match(r"^gemini(?:-live)?-(\d+)", id)
    return m !== nothing && parse(Int, m.captures[1]) >= 3
end

function _google_user_parts(m::UserMessage)
    if m.content isa AbstractString
        return Any[Dict{String,Any}("text" => String(m.content))]
    end
    parts = Any[]
    for c in m.content
        if c isa TextContent
            push!(parts, Dict{String,Any}("text" => c.text))
        elseif c isa ImageContent
            push!(parts, Dict{String,Any}(
                "inlineData" => Dict{String,Any}("mimeType" => c.mime_type, "data" => c.data)))
        end
    end
    return parts
end

function _google_assistant_parts(model::Model, m::AssistantMessage)
    same_model = m.provider == model.provider && m.model == model.id
    parts = Any[]
    for c in m.content
        if c isa TextContent
            sig = same_model ? c.text_signature : nothing
            isempty(strip(c.text)) && sig === nothing && continue
            part = Dict{String,Any}("text" => c.text)
            sig === nothing || (part["thoughtSignature"] = sig)
            push!(parts, part)
        elseif c isa ThinkingContent
            if same_model
                sig = c.thinking_signature
                isempty(strip(c.thinking)) && sig === nothing && continue
                part = Dict{String,Any}("thought" => true, "text" => c.thinking)
                sig === nothing || (part["thoughtSignature"] = sig)
                push!(parts, part)
            else
                isempty(strip(c.thinking)) && continue
                push!(parts, Dict{String,Any}("text" => c.thinking))
            end
        elseif c isa ToolCall
            call = Dict{String,Any}("name" => c.name, "args" => c.arguments)
            if _google_requires_tool_call_id(model) && !isempty(c.id)
                call["id"] = c.id
            end
            part = Dict{String,Any}("functionCall" => call)
            sig = same_model ? c.thought_signature : nothing
            sig === nothing || (part["thoughtSignature"] = sig)
            push!(parts, part)
        end
    end
    return parts
end

function _google_tool_result_part(model::Model, m::ToolResultMessage)
    text = content_text(m.content)
    response = m.is_error ? Dict{String,Any}("error" => text) : Dict{String,Any}("output" => text)
    fr = Dict{String,Any}("name" => m.tool_name, "response" => response)
    if _google_requires_tool_call_id(model) && !isempty(m.tool_call_id)
        fr["id"] = m.tool_call_id
    end
    return Dict{String,Any}("functionResponse" => fr)
end

function _google_contents(model::Model, messages)
    contents = Any[]
    system_parts = String[]
    for m in messages
        if m isa SystemMessage
            text = system_text(m)
            isempty(strip(text)) || push!(system_parts, text)
        elseif m isa UserMessage
            parts = _google_user_parts(m)
            isempty(parts) || push!(contents, Dict{String,Any}("role" => "user", "parts" => parts))
        elseif m isa AssistantMessage
            parts = _google_assistant_parts(model, m)
            isempty(parts) || push!(contents, Dict{String,Any}("role" => "model", "parts" => parts))
        elseif m isa ToolResultMessage
            part = _google_tool_result_part(model, m)
            last = isempty(contents) ? nothing : contents[end]
            if last isa AbstractDict && get(last, "role", "") == "user" &&
               any(p -> p isa AbstractDict && haskey(p, "functionResponse"), get(last, "parts", Any[]))
                push!(last["parts"], part)
            else
                push!(contents, Dict{String,Any}("role" => "user", "parts" => Any[part]))
            end
        end
    end
    return contents, join(system_parts, "\n\n")
end

function _google_tool_choice(model::Model, opts::StreamOptions)
    v = get(model.compat, "toolChoice", nothing)
    v === nothing && (v = get(opts.identity, "toolChoice", nothing))
    v === nothing && (v = get(opts.identity, "tool_choice", nothing))
    return v
end

function _google_tool_mode(value)
    value === nothing && return nothing
    s = value isa Symbol ? string(value) : String(value)
    s = lowercase(strip(s))
    s == "any" && return "ANY"
    s == "none" && return "NONE"
    s == "auto" && return "AUTO"
    return nothing
end

function _google_uses_thinking_level(model::Model)
    get(model.compat, "thinkingLevel", false) === true && return true
    id = lowercase(model.id)
    return occursin(r"gemini-3(?:\.\d+)?-(?:pro|flash)", id) ||
           occursin(r"gemini-(?:[4-9]|[1-9]\d)", id) ||
           id == "gemini-flash-latest" || id == "gemini-flash-lite-latest" ||
           occursin(r"gemma-?4", id)
end

function _google_thinking_config(model::Model, opts::StreamOptions)
    model.reasoning || return nothing
    allowed = get(model.compat, "supportsThinking",
                  get(model.compat, "supportsThinkingConfig", true))
    allowed === false && return nothing
    raw = something(opts.reasoning, get(model.compat, "thinkingLevel", nothing))
    level = nothing
    if raw isa Symbol
        level = lowercase(string(raw))
    elseif raw isa AbstractString
        level = lowercase(strip(String(raw)))
    end
    budget_override = get(model.compat, "thinkingBudget", nothing)
    config = Dict{String,Any}("includeThoughts" => true)
    if level === nothing || level == "off"
        budget_override === nothing && return nothing
        config["thinkingBudget"] = Int(budget_override)
        return config
    end
    level in ("minimal", "low", "medium", "high") || (level = "high")
    if budget_override !== nothing
        config["thinkingBudget"] = Int(budget_override)
    elseif _google_uses_thinking_level(model)
        config["thinkingLevel"] = uppercase(level)
    else
        budget = get(opts.thinking_budgets, level, nothing)
        budget === nothing && (budget = get(opts.thinking_budgets, "low", 2048))
        config["thinkingBudget"] = Int(budget)
    end
    return config
end

function _google_supports_strict(model::Model)
    configured = get(model.compat, "supportsStrictMode", nothing)
    configured === nothing || return configured === true
    m = match(r"gemini[-_/]?(\d+)", lowercase(model.id))
    return m !== nothing && parse(Int, m.captures[1]) >= 3
end

function build_google_body(model::Model, ctx::LLMContext, opts::StreamOptions)
    contents, system = _google_contents(model, ctx.messages)
    body = Dict{String,Any}("contents" => contents)
    if !isempty(system)
        body["systemInstruction"] = Dict{String,Any}(
            "parts" => Any[Dict{String,Any}("text" => system)])
    end
    generation = Dict{String,Any}()
    opts.temperature === nothing || (generation["temperature"] = opts.temperature)
    generation["maxOutputTokens"] = max(1, something(opts.max_tokens, model.max_tokens))
    thinking = _google_thinking_config(model, opts)
    thinking === nothing || (generation["thinkingConfig"] = thinking)
    merge_sampling_params!(generation, opts)
    isempty(generation) || (body["generationConfig"] = generation)
    tools = current_tools(ctx.messages)
    if !isempty(tools)
        declarations = Any[]
        any_strict = false
        supports_strict = _google_supports_strict(model)
        for t in tools
            d = tool_declaration_json(t)
            parameters, strict = strict_tool_parameters(t, model; supports_default=supports_strict)
            strict === true && (any_strict = true)
            push!(declarations, Dict{String,Any}(
                "name" => get(d, "name", ""),
                "description" => get(d, "description", ""),
                "parameters" => parameters))
        end
        body["tools"] = Any[Dict{String,Any}("functionDeclarations" => declarations)]
        choice = _google_tool_choice(model, opts)
        mode = _google_tool_mode(choice)
        if any_strict && !(choice isa Symbol || choice isa AbstractString ?
                           lowercase(String(choice)) in ("none", "any") : false)
            mode = "VALIDATED"
        end
        mode === nothing || (body["toolConfig"] = Dict{String,Any}(
            "functionCallingConfig" => Dict{String,Any}("mode" => mode)))
    end
    return body
end

function _google_retain_signature(existing, incoming)
    incoming isa AbstractString && !isempty(incoming) && return String(incoming)
    return existing
end

function _close_google_block!(s, partial::AssistantMessage, open_index::Ref{Union{Nothing,Int}})
    idx = open_index[]
    idx === nothing && return nothing
    block = partial.content[idx]
    if block isa TextContent
        push_event!(s, TextEndEvent(idx, block.text, partial))
    elseif block isa ThinkingContent
        push_event!(s, ThinkingEndEvent(idx, block.thinking, partial))
    end
    open_index[] = nothing
    return nothing
end

function _google_usage!(partial::AssistantMessage, usage)
    usage isa AbstractDict || return nothing
    prompt = Int(get(usage, "promptTokenCount", 0))
    cached = Int(get(usage, "cachedContentTokenCount", 0))
    candidates = Int(get(usage, "candidatesTokenCount", 0))
    thoughts = Int(get(usage, "thoughtsTokenCount", 0))
    u = partial.usage
    u.cache_read = max(0, cached)
    u.input = max(0, prompt - cached)
    u.output = max(0, candidates) + max(0, thoughts)
    u.reasoning = max(0, thoughts)
    u.total_tokens = Int(get(usage, "totalTokenCount", u.input + u.cache_read + u.output))
    return nothing
end

function _google_stop_reason(reason::String, partial::AssistantMessage)
    reason == "STOP" && return "stop"
    reason == "MAX_TOKENS" && return "length"
    if reason in ("SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII",
                  "IMAGE_SAFETY", "IMAGE_PROHIBITED_CONTENT", "IMAGE_RECITATION", "IMAGE_OTHER")
        partial.error_message = "Google blocked the response: $(reason)"
        return "error"
    end
    partial.error_message = "Google returned finish reason: $(reason)"
    return "error"
end

# Written under a lock so concurrent streams never produce the same generated id.
const _GOOGLE_TOOL_SEQ = Ref{Int}(0)
const _GOOGLE_TOOL_SEQ_LOCK = ReentrantLock()

function _google_tool_call_id(partial::AssistantMessage, name::String, provided)
    if provided isa AbstractString && !isempty(provided) &&
       !any(c -> c isa ToolCall && c.id == provided, partial.content)
        return String(provided)
    end
    seq = lock(_GOOGLE_TOOL_SEQ_LOCK) do
        _GOOGLE_TOOL_SEQ[] += 1
    end
    return "$(name)_$(time_millis())_$(seq)"
end

function _consume_google_stream(s, io, model::Model, opts::StreamOptions,
                                partial::AssistantMessage, started::Ref{Bool})
    open_index = Ref{Union{Nothing,Int}}(nothing)
    final_reason = Ref{Union{Nothing,String}}(nothing)
    stream_error = Ref{Union{Nothing,String}}(nothing)
    blocks = partial.content

    function ensure_block!(kind::Symbol)
        idx = open_index[]
        if idx === nothing || (kind == :thinking && !(blocks[idx] isa ThinkingContent)) ||
           (kind == :text && !(blocks[idx] isa TextContent))
            _close_google_block!(s, partial, open_index)
            if kind == :thinking
                push!(blocks, ThinkingContent("", nothing, false))
            else
                push!(blocks, TextContent("", nothing))
            end
            idx = length(blocks)
            open_index[] = idx
            started[] = true
            push_event!(s, kind == :thinking ? ThinkingStartEvent(idx, partial) :
                                               TextStartEvent(idx, partial))
        end
        return idx
    end

    foreach_sse(io; signal=opts.signal) do ev
        is_aborted(opts.signal) && return
        data = ev.data
        data == "[DONE]" && return
        chunk = try
            json_parse(data)
        catch err
            @debug "bad Google SSE JSON chunk" _group=LOG_TAG exception=(err, catch_backtrace())
            return
        end
        chunk isa AbstractDict || return
        if opts.on_provider_stream_event !== nothing
            try
                opts.on_provider_stream_event(chunk, model)
            catch err
                @debug "provider stream observer failed" _group=LOG_TAG exception=(err, catch_backtrace())
            end
        end
        if haskey(chunk, "error")
            err = chunk["error"]
            message = err isa AbstractDict ? get(err, "message", nothing) : nothing
            stream_error[] = message isa AbstractString ? String(message) : "Google stream error"
            final_reason[] = "error"
            return
        end
        if partial.response_id === nothing
            rid = get(chunk, "responseId", nothing)
            rid isa AbstractString && !isempty(rid) && (partial.response_id = String(rid))
        end
        feedback = get(chunk, "promptFeedback", nothing)
        if feedback isa AbstractDict
            blocked = get(feedback, "blockReason", nothing)
            if blocked isa AbstractString && !isempty(blocked)
                stream_error[] = "Google blocked the prompt: $(blocked)"
                final_reason[] = "error"
            end
        end
        candidates = get(chunk, "candidates", nothing)
        if candidates isa AbstractVector && !isempty(candidates)
            candidate = candidates[1]
            if candidate isa AbstractDict
                content = get(candidate, "content", nothing)
                if content isa AbstractDict
                    parts = get(content, "parts", nothing)
                    if parts isa AbstractVector
                        for part in parts
                            part isa AbstractDict || continue
                            signature = get(part, "thoughtSignature", nothing)
                            if haskey(part, "functionCall")
                                _close_google_block!(s, partial, open_index)
                                call = part["functionCall"]
                                call isa AbstractDict || continue
                                name = get(call, "name", "")
                                name isa AbstractString || (name = "")
                                args = get(call, "args", nothing)
                                args isa AbstractDict || (args = Dict{String,Any}())
                                id = _google_tool_call_id(partial, String(name), get(call, "id", nothing))
                                tool = ToolCall(id, String(name),
                                                Dict{String,Any}(String(k) => plain(v) for (k, v) in args);
                                                thought_signature=signature isa AbstractString &&
                                                                  !isempty(signature) ? String(signature) : nothing)
                                push!(blocks, tool)
                                idx = length(blocks)
                                started[] = true
                                push_event!(s, ToolCallStartEvent(idx, partial))
                                push_event!(s, ToolCallDeltaEvent(idx, json_write(tool.arguments), partial))
                                push_event!(s, ToolCallEndEvent(idx, tool, partial))
                            elseif haskey(part, "text")
                                text = part["text"]
                                text isa AbstractString || continue
                                thought = get(part, "thought", false) === true
                                idx = ensure_block!(thought ? :thinking : :text)
                                delta = String(text)
                                if thought
                                    old = blocks[idx]::ThinkingContent
                                    blocks[idx] = ThinkingContent(old.thinking * delta,
                                        _google_retain_signature(old.thinking_signature, signature),
                                        old.redacted)
                                    if !isempty(delta)
                                        started[] = true
                                        push_event!(s, ThinkingDeltaEvent(idx, delta, partial))
                                    end
                                else
                                    old = blocks[idx]::TextContent
                                    blocks[idx] = TextContent(old.text * delta,
                                        _google_retain_signature(old.text_signature, signature))
                                    if !isempty(delta)
                                        started[] = true
                                        push_event!(s, TextDeltaEvent(idx, delta, partial))
                                    end
                                end
                            end
                        end
                    end
                end
                reason = get(candidate, "finishReason", nothing)
                reason isa AbstractString && !isempty(reason) && (final_reason[] = String(reason))
            end
        end
        _google_usage!(partial, get(chunk, "usageMetadata", nothing))
    end

    _close_google_block!(s, partial, open_index)
    if stream_error[] !== nothing
        partial.error_message = stream_error[]
        return "error"
    end
    if is_aborted(opts.signal)
        return "aborted"
    end
    reason = final_reason[]
    if reason === nothing
        partial.error_message = "Google stream ended without a finish reason"
        return "error"
    end
    reason == "error" && return "error"
    stop = _google_stop_reason(reason, partial)
    if stop == "stop" && any(c -> c isa ToolCall, partial.content)
        stop = "toolUse"
    end
    return stop
end

function _google_fail!(s, partial::AssistantMessage, start_ns, message::String)
    partial.stop_reason = "error"
    partial.error_message = message
    partial.duration_ms = _duration_ms(start_ns)
    @error "google provider request failed" _group=LOG_TAG model=partial.model error=message
    push_event!(s, ErrorEvent("error", partial))
    return nothing
end

function _google_run!(s, model::Model, opts::StreamOptions, partial::AssistantMessage,
                      start_ns, url::String, headers::Dict{String,String}, body)
    if opts.on_payload !== nothing
        replaced = opts.on_payload(body, model)
        replaced !== nothing && (body = replaced)
    end
    payload = json_write(body)
    max_retries = max(0, opts.max_retries)
    attempt = 0
    last_error = nothing
    while true
        attempt += 1
        started = Ref(false)
        outcome = try
            open_http_stream("POST", url, headers, payload; timeout_ms=opts.timeout_ms, signal=opts.signal) do io, status, resp_headers
                opts.on_response !== nothing && opts.on_response(status, resp_headers, model)
                if status < 200 || status >= 300
                    return (:http_error, status, read_error_body(io), resp_headers)
                end
                return (:ok, _consume_google_stream(s, io, model, opts, partial, started))
            end
        catch err
            if is_aborted(opts.signal)
                return (:aborted, err)
            end
            return (:exception, err)
        end
        if outcome[1] === :ok
            if is_aborted(opts.signal) || outcome[2] == "aborted"
                partial.stop_reason = "aborted"
                partial.error_message = "Request aborted"
                partial.duration_ms = _duration_ms(start_ns)
                push_event!(s, ErrorEvent("aborted", partial))
                return nothing
            end
            stop = outcome[2] === nothing ? "stop" : String(outcome[2])
            if stop == "error" && partial.error_message === nothing
                partial.error_message = "Provider request failed"
            end
            apply_cost!(partial.usage, model.cost)
            partial.duration_ms = _duration_ms(start_ns)
            partial.stop_reason = stop
            if stop == "error"
                @error "google provider stream ended in error" _group=LOG_TAG model=model.id error=partial.error_message
                push_event!(s, ErrorEvent("error", partial))
            else
                push_event!(s, DoneEvent(stop, partial))
            end
            return nothing
        elseif outcome[1] === :aborted
            partial.stop_reason = "aborted"
            partial.error_message = "Request aborted"
            partial.duration_ms = _duration_ms(start_ns)
            push_event!(s, ErrorEvent("aborted", partial))
            return nothing
        elseif outcome[1] === :http_error
            status, body_text, resp_headers = outcome[2], outcome[3], outcome[4]
            last_error = "HTTP $(status): $(body_text)"
            if should_provider_retry(status) && attempt <= max_retries && !started[]
                wait_ms = something(retry_after_ms(resp_headers; cap_ms=opts.max_retry_delay_ms),
                                    backoff_ms(attempt; cap_ms=opts.max_retry_delay_ms))
                @warn "provider HTTP retry" _group=LOG_TAG status=status attempt=attempt
                sleep_abortable(wait_ms / 1000, opts.signal) && begin
                    partial.stop_reason = "aborted"
                    partial.error_message = "Request aborted"
                    partial.duration_ms = _duration_ms(start_ns)
                    push_event!(s, ErrorEvent("aborted", partial))
                    return nothing
                end
                continue
            end
        else
            last_error = sprint(showerror, outcome[2])
            if attempt <= max_retries && !started[]
                wait_ms = backoff_ms(attempt; cap_ms=opts.max_retry_delay_ms)
                @warn "provider connection retry" _group=LOG_TAG attempt=attempt
                sleep_abortable(wait_ms / 1000, opts.signal) && begin
                    partial.stop_reason = "aborted"
                    partial.error_message = "Request aborted"
                    partial.duration_ms = _duration_ms(start_ns)
                    push_event!(s, ErrorEvent("aborted", partial))
                    return nothing
                end
                continue
            end
        end
        partial.stop_reason = "error"
        partial.error_message = something(last_error, "Provider request failed")
        partial.duration_ms = _duration_ms(start_ns)
        @error "provider request failed" _group=LOG_TAG model=model.id error=partial.error_message
        push_event!(s, ErrorEvent("error", partial))
        return nothing
    end
end

function stream_google_generative(model::Model, ctx::LLMContext, opts::StreamOptions)
    return AssistantMessageEventStream() do s
        start_ns = time_ns()
        partial = empty_assistant(model)
        partial.thinking_level = opts.reasoning
        push_event!(s, StartEvent(partial))
        api_key = _google_api_key(model, opts)
        if api_key === nothing
            _google_fail!(s, partial, start_ns, "No API key for provider: $(model.provider)")
            return
        end
        url = _google_generative_url(model)
        headers = merged_headers(Dict{String,String}(
            "content-type" => "application/json",
            "x-goog-api-key" => api_key,
            "user-agent" => "pikit/0.1.0",
        ), opts.headers)
        body = build_google_body(model, ctx, opts)
        _google_run!(s, model, opts, partial, start_ns, url, headers, body)
    end
end

function stream_google_vertex(model::Model, ctx::LLMContext, opts::StreamOptions)
    return AssistantMessageEventStream() do s
        start_ns = time_ns()
        partial = empty_assistant(model)
        partial.thinking_level = opts.reasoning
        push_event!(s, StartEvent(partial))
        project = _google_vertex_project(model, opts)
        location = _google_vertex_location(model, opts)
        if project === nothing
            _google_fail!(s, partial, start_ns,
                "Vertex AI requires a project ID. Set GOOGLE_CLOUD_PROJECT/GCLOUD_PROJECT or pass project in options.")
            return
        end
        if location === nothing
            _google_fail!(s, partial, start_ns,
                "Vertex AI requires a location. Set GOOGLE_CLOUD_LOCATION or pass location in options.")
            return
        end
        auth = _google_vertex_auth(model, opts)
        if auth[1] === :error
            _google_fail!(s, partial, start_ns, String(auth[2]))
            return
        end
        url = _google_vertex_url(model, project, location)
        headers = merged_headers(Dict{String,String}(
            "content-type" => "application/json",
            "authorization" => "Bearer $(auth[2])",
            "user-agent" => "pikit/0.1.0",
        ), opts.headers)
        body = build_google_body(model, ctx, opts)
        _google_run!(s, model, opts, partial, start_ns, url, headers, body)
    end
end
