const LOG_TAG = "ai_provider_mistral"

const MISTRAL_TOOL_CALL_ID_LENGTH = 9
const MISTRAL_MAX_ERROR_BODY_CHARS = 4000

# ---------------------------------------------------------------------------
# Tool call ID normalization
#
# Mistral requires exactly nine alphanumeric characters per tool call id. The
# normalizer keeps a per-request forward map (original => normalized) and a
# reverse map (normalized => original) so a normalized id always maps back to
# the same call and two calls can never share one id.
# ---------------------------------------------------------------------------

mutable struct MistralToolIdNormalizer
    ids::Dict{String,String}
    owners::Dict{String,String}
end
MistralToolIdNormalizer() = MistralToolIdNormalizer(Dict{String,String}(), Dict{String,String}())

function _mistral_alnum(value::AbstractString)
    return String(filter(c -> ('a' <= c <= 'z') || ('A' <= c <= 'Z') || ('0' <= c <= '9'), value))
end

function _mistral_hash36(seed::AbstractString)
    h = UInt64(0xcbf29ce484222325)
    for byte in codeunits(seed)
        h ⊻= UInt64(byte)
        h *= UInt64(0x100000001b3)
    end
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    out = IOBuffer()
    if h == 0
        write(out, '0')
    else
        while h > 0
            print(out, digits[Int(h % 36) + 1])
            h ÷= 36
        end
    end
    return String(take!(out))
end

function _mistral_derive_id(id::AbstractString, attempt::Int)
    normalized = _mistral_alnum(id)
    if attempt == 0 && length(normalized) == MISTRAL_TOOL_CALL_ID_LENGTH
        return normalized
    end
    seed_base = isempty(normalized) ? String(id) : normalized
    seed = attempt == 0 ? seed_base : string(seed_base, ":", attempt)
    hashed = _mistral_hash36(seed)
    candidate = first(hashed, MISTRAL_TOOL_CALL_ID_LENGTH)
    return rpad(candidate, MISTRAL_TOOL_CALL_ID_LENGTH, '0')
end

function normalize_mistral_tool_id!(n::MistralToolIdNormalizer, id::AbstractString)
    key = String(id)
    existing = get(n.ids, key, nothing)
    existing === nothing || return existing
    attempt = 0
    while true
        candidate = _mistral_derive_id(key, attempt)
        owner = get(n.owners, candidate, nothing)
        if owner === nothing || owner == key
            n.ids[key] = candidate
            n.owners[candidate] = key
            return candidate
        end
        attempt += 1
    end
end

# ---------------------------------------------------------------------------
# Request translation
# ---------------------------------------------------------------------------

function mistral_message(m::SystemMessage, model::Model, norm::MistralToolIdNormalizer)
    text = system_text(m)
    isempty(text) && return nothing
    return Dict{String,Any}("role" => "system", "content" => text)
end

function mistral_message(m::UserMessage, model::Model, norm::MistralToolIdNormalizer)
    if m.content isa AbstractString
        return Dict{String,Any}("role" => "user", "content" => m.content)
    end
    supports_images = "image" in model.input
    parts = Any[]
    had_images = false
    for c in m.content
        if c isa TextContent
            push!(parts, Dict{String,Any}("type" => "text", "text" => c.text))
        elseif c isa ImageContent
            had_images = true
            supports_images || continue
            push!(parts, Dict{String,Any}("type" => "image_url",
                "image_url" => "data:$(c.mime_type);base64,$(c.data)"))
        end
    end
    if isempty(parts)
        had_images || return nothing
        return Dict{String,Any}("role" => "user",
                                "content" => "(image omitted: model does not support images)")
    end
    return Dict{String,Any}("role" => "user", "content" => parts)
end

function mistral_message(m::AssistantMessage, model::Model, norm::MistralToolIdNormalizer)
    parts = Any[]
    calls = Any[]
    for c in m.content
        if c isa TextContent
            isempty(strip(c.text)) && continue
            push!(parts, Dict{String,Any}("type" => "text", "text" => c.text))
        elseif c isa ThinkingContent
            isempty(strip(c.thinking)) && continue
            push!(parts, Dict{String,Any}("type" => "thinking",
                "thinking" => Any[Dict{String,Any}("type" => "text", "text" => c.thinking)]))
        elseif c isa ToolCall
            push!(calls, Dict{String,Any}(
                "id" => normalize_mistral_tool_id!(norm, c.id),
                "type" => "function",
                "function" => Dict{String,Any}("name" => c.name,
                                               "arguments" => json_write(c.arguments)),
                "index" => 0,
            ))
        end
    end
    isempty(parts) && isempty(calls) && return nothing
    message = Dict{String,Any}("role" => "assistant", "prefix" => false)
    isempty(parts) || (message["content"] = parts)
    isempty(calls) || (message["tool_calls"] = calls)
    return message
end

function mistral_message(m::ToolResultMessage, model::Model, norm::MistralToolIdNormalizer)
    text = content_text(m.content)
    if isempty(strip(text))
        text = m.is_error ? "[tool error] (no tool output)" : "(no tool output)"
    elseif m.is_error
        text = "[tool error] " * text
    end
    content = text
    if "image" in model.input
        parts = Any[Dict{String,Any}("type" => "text", "text" => text)]
        for c in m.content
            c isa ImageContent || continue
            push!(parts, Dict{String,Any}("type" => "image_url",
                "image_url" => "data:$(c.mime_type);base64,$(c.data)"))
        end
        content = parts
    end
    return Dict{String,Any}("role" => "tool",
                            "tool_call_id" => normalize_mistral_tool_id!(norm, m.tool_call_id),
                            "name" => m.tool_name,
                            "content" => content)
end

mistral_message(::AbstractMessage, ::Model, ::MistralToolIdNormalizer) = nothing

function _mistral_function_tool(t)
    d = tool_declaration_json(t)
    return Dict{String,Any}("type" => "function", "function" => Dict{String,Any}(
        "name" => String(d["name"]),
        "description" => String(get(d, "description", "")),
        "parameters" => get(d, "parameters", Dict{String,Any}()),
        "strict" => false,
    ))
end

function _mistral_tool_choice(model::Model)
    raw = get(model.compat, "toolChoice", nothing)
    raw === nothing && return nothing
    raw isa Symbol && (raw = String(raw))
    if raw isa AbstractString
        value = String(raw)
        value in ("auto", "none", "any", "required") && return value
        return Dict{String,Any}("type" => "function",
                                "function" => Dict{String,Any}("name" => value))
    end
    raw isa AbstractDict || return nothing
    function_spec = get(raw, "function", nothing)
    name = function_spec isa AbstractDict ? get(function_spec, "name", nothing) : function_spec
    name === nothing && (name = get(raw, "name", nothing))
    name === nothing && return nothing
    return Dict{String,Any}("type" => "function",
                            "function" => Dict{String,Any}("name" => String(name)))
end

function _mistral_effort(value::AbstractString)
    value == "xhigh" && return "max"
    value == "minimal" && return "low"
    return String(value)
end

function _mistral_reasoning_fields!(body::AbstractDict, model::Model, opts::StreamOptions)
    level = opts.reasoning
    level === nothing && return body
    level == "off" && return body
    model.reasoning || return body
    get(model.compat, "supportsReasoning", true) == false && return body
    if isempty(model.thinking_level_map)
        body["prompt_mode"] = "reasoning"
    else
        effort = get(model.thinking_level_map, level, "high")
        effort === nothing && return body
        body["reasoning_effort"] = _mistral_effort(effort)
    end
    return body
end

function build_mistral_body(model::Model, ctx::LLMContext, opts::StreamOptions)
    norm = MistralToolIdNormalizer()
    messages = Any[]
    for m in ctx.messages
        translated = mistral_message(m, model, norm)
        translated === nothing || push!(messages, translated)
    end
    body = Dict{String,Any}(
        "model" => model.id,
        "stream" => true,
        "messages" => messages,
    )
    tools = current_tools(ctx.messages)
    isempty(tools) || (body["tools"] = Any[_mistral_function_tool(t) for t in tools])
    choice = _mistral_tool_choice(model)
    choice === nothing || (body["tool_choice"] = choice)
    opts.temperature === nothing || (body["temperature"] = opts.temperature)
    body["max_tokens"] = something(opts.max_tokens, model.max_tokens)
    _mistral_reasoning_fields!(body, model, opts)
    if cache_mode(opts) != "none" && opts.session_id !== nothing
        body["prompt_cache_key"] = opts.session_id
    end
    merge_sampling_params!(body, opts)
    return body
end

# ---------------------------------------------------------------------------
# Streaming
# ---------------------------------------------------------------------------

struct MistralStreamDone <: Exception end

mutable struct MistralToolState
    content_index::Int
    id::String
    name::String
    buffer::IOBuffer
end

function _mistral_parse_arguments(text::AbstractString)
    isempty(strip(text)) && return Dict{String,Any}(), nothing
    try
        parsed = json_parse(text)
        if parsed isa AbstractDict
            return Dict{String,Any}(String(k) => plain(v) for (k, v) in parsed), nothing
        end
    catch err
        @debug "tool arguments were not valid JSON" _group=LOG_TAG exception=(err, catch_backtrace())
    end
    return Dict{String,Any}(), "Model produced invalid JSON for tool arguments: $(text)"
end

function _finalize_mistral_tool!(s, partial, st::MistralToolState)
    args, err = _mistral_parse_arguments(String(take!(st.buffer)))
    call = ToolCall(st.id, st.name, args; arguments_error=err)
    partial.content[st.content_index] = call
    push_event!(s, ToolCallEndEvent(st.content_index, call, partial))
    return nothing
end

function _mistral_stop_reason(reason::AbstractString, partial::AssistantMessage)
    if reason == "stop" || reason == "end_turn"
        return "stop"
    elseif reason == "length" || reason == "model_length"
        return "length"
    elseif reason == "tool_calls"
        return "toolUse"
    elseif reason == "error"
        partial.error_message = "Provider stopped with: error (server error)"
        return "error"
    end
    partial.error_message = "Provider stopped with: $(reason)"
    return "error"
end

function _mistral_cached_tokens(u::AbstractDict)
    for (key, value) in (
        ("prompt_tokens_details", "cached_tokens"),
        ("promptTokensDetails", "cachedTokens"),
        ("prompt_token_details", "cached_tokens"),
        ("promptTokenDetails", "cachedTokens"),
    )
        details = get(u, key, nothing)
        details isa AbstractDict || continue
        cached = get(details, value, nothing)
        cached isa Real && return max(0, Int(cached))
    end
    for key in ("num_cached_tokens", "numCachedTokens")
        cached = get(u, key, nothing)
        cached isa Real && return max(0, Int(cached))
    end
    return 0
end

function _mistral_apply_usage!(partial::AssistantMessage, u)
    u isa AbstractDict || return
    usage = partial.usage
    prompt_tokens = Int(get(u, "prompt_tokens", usage.input))
    cached = min(prompt_tokens, _mistral_cached_tokens(u))
    usage.input = max(0, prompt_tokens - cached)
    usage.output = Int(get(u, "completion_tokens", usage.output))
    usage.cache_read = cached
    usage.cache_write = 0
    usage.total_tokens = Int(get(u, "total_tokens",
                                 usage.input + usage.output + usage.cache_read + usage.cache_write))
    return
end

function _consume_mistral_stream(s, io, model, opts, partial, started::Ref{Bool})
    signal = opts.signal
    norm = MistralToolIdNormalizer()
    open_text = Ref{Union{Nothing,Int}}(nothing)
    open_thinking = Ref{Union{Nothing,Int}}(nothing)
    tools = Dict{Any,MistralToolState}()
    final_reason = Ref{Union{Nothing,String}}(nothing)

    close_text = () -> begin
        idx = open_text[]
        idx === nothing && return
        block = partial.content[idx]
        block isa TextContent && push_event!(s, TextEndEvent(idx, block.text, partial))
        open_text[] = nothing
    end
    close_thinking = () -> begin
        idx = open_thinking[]
        idx === nothing && return
        block = partial.content[idx]
        block isa ThinkingContent && push_event!(s, ThinkingEndEvent(idx, block.thinking, partial))
        open_thinking[] = nothing
    end

    function append_text!(delta::String)
        close_thinking()
        idx = open_text[]
        if idx === nothing
            push!(partial.content, TextContent("", nothing))
            idx = length(partial.content)
            open_text[] = idx
            push_event!(s, TextStartEvent(idx, partial))
        end
        old = partial.content[idx]::TextContent
        partial.content[idx] = TextContent(old.text * delta, old.text_signature)
        push_event!(s, TextDeltaEvent(idx, delta, partial))
    end

    function append_thinking!(delta::String)
        close_text()
        idx = open_thinking[]
        if idx === nothing
            push!(partial.content, ThinkingContent("", nothing, false))
            idx = length(partial.content)
            open_thinking[] = idx
            push_event!(s, ThinkingStartEvent(idx, partial))
        end
        old = partial.content[idx]::ThinkingContent
        partial.content[idx] = ThinkingContent(old.thinking * delta, old.thinking_signature, old.redacted)
        push_event!(s, ThinkingDeltaEvent(idx, delta, partial))
    end

    function append_tool!(key, id, name, args_delta::String)
        close_text(); close_thinking()
        st = get(tools, key, nothing)
        if st === nothing
            raw_id = id === nothing ? "" : String(id)
            isempty(raw_id) && (raw_id = "toolcall:$(key)")
            normalized = normalize_mistral_tool_id!(norm, raw_id)
            st = MistralToolState(0, normalized, something(name, ""), IOBuffer())
            push!(partial.content, ToolCall(st.id, st.name, Dict{String,Any}()))
            st.content_index = length(partial.content)
            tools[key] = st
            push_event!(s, ToolCallStartEvent(st.content_index, partial))
        else
            if name !== nothing && isempty(st.name)
                st.name = String(name)
                partial.content[st.content_index] = ToolCall(st.id, st.name, Dict{String,Any}())
            end
        end
        isempty(args_delta) || write(st.buffer, args_delta)
        push_event!(s, ToolCallDeltaEvent(st.content_index, args_delta, partial))
    end

    function append_content_items!(items)
        for item in items
            if item isa AbstractString
                isempty(item) && continue
                started[] = true
                append_text!(String(item))
            elseif item isa AbstractDict
                kind = get(item, "type", nothing)
                if kind == "thinking"
                    raw_parts = get(item, "thinking", Any[])
                    raw_parts isa AbstractVector || continue
                    text = join((String(get(p, "text", "")) for p in raw_parts if p isa AbstractDict
                                 && get(p, "text", nothing) isa AbstractString), "")
                    isempty(text) && continue
                    started[] = true
                    append_thinking!(text)
                elseif kind == "text"
                    text = get(item, "text", nothing)
                    text isa AbstractString || continue
                    isempty(text) && continue
                    started[] = true
                    append_text!(String(text))
                end
            end
        end
    end

    try
        foreach_sse(io; signal=signal) do ev
            is_aborted(signal) && return
            data = ev.data
            data == "[DONE]" && throw(MistralStreamDone())
            chunk = try
                json_parse(data)
            catch err
                @debug "bad SSE JSON chunk" _group=LOG_TAG exception=(err, catch_backtrace())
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
            if partial.response_id === nothing
                rid = get(chunk, "id", nothing)
                rid isa AbstractString && !isempty(rid) && (partial.response_id = String(rid))
            end
            _mistral_apply_usage!(partial, get(chunk, "usage", nothing))
            choices = get(chunk, "choices", Any[])
            choices isa AbstractVector && !isempty(choices) || return
            choice = choices[1]
            choice isa AbstractDict || return
            fr = get(choice, "finish_reason", nothing)
            fr isa AbstractString && !isempty(fr) && (final_reason[] = String(fr))
            delta = get(choice, "delta", nothing)
            delta isa AbstractDict || return
            content = get(delta, "content", nothing)
            if content isa AbstractString
                isempty(content) || (started[] = true; append_text!(String(content)))
            elseif content isa AbstractVector
                append_content_items!(content)
            end
            raw_calls = get(delta, "tool_calls", nothing)
            raw_calls isa AbstractVector || return
            for tc in raw_calls
                tc isa AbstractDict || continue
                index = get(tc, "index", nothing)
                id = get(tc, "id", nothing)
                key = index isa Real ? Int(index) : (id isa AbstractString ? String(id) : "0")
                fn = get(tc, "function", nothing)
                name = fn isa AbstractDict ? get(fn, "name", nothing) : nothing
                args = fn isa AbstractDict ? get(fn, "arguments", "") : ""
                args_delta = args isa AbstractString ? String(args) :
                             (args === nothing ? "" : json_write(args))
                started[] = true
                append_tool!(key, id, name isa AbstractString ? String(name) : nothing, args_delta)
            end
        end
    catch err
        err isa MistralStreamDone || rethrow()
    end

    close_text()
    close_thinking()
    ordered = sort(collect(values(tools)); by=st -> st.content_index)
    for st in ordered
        _finalize_mistral_tool!(s, partial, st)
    end
    return final_reason[]
end

function stream_mistral(model::Model, ctx::LLMContext, opts::StreamOptions)
    return AssistantMessageEventStream() do s
        start_ns = time_ns()
        partial = empty_assistant(model)
        partial.thinking_level = opts.reasoning
        push_event!(s, StartEvent(partial))
        url = rstrip(model.base_url, '/') * "/v1/chat/completions"
        body = build_mistral_body(model, ctx, opts)
        if opts.on_payload !== nothing
            replaced = opts.on_payload(body, model)
            replaced !== nothing && (body = replaced)
        end
        payload = json_write(body)
        headers = merged_headers(Dict{String,String}(
            "content-type" => "application/json",
            "accept" => "text/event-stream",
            "authorization" => "Bearer $(something(opts.api_key, ""))",
            "user-agent" => "pikit/0.1.0",
        ), opts.headers)
        max_retries = max(0, opts.max_retries)
        attempt = 0
        last_error = nothing
        while true
            attempt += 1
            started = Ref(false)
            outcome = try
                open_http_stream("POST", url, headers, payload;
                                 timeout_ms=opts.timeout_ms, signal=opts.signal) do io, status, resp_headers
                    opts.on_response !== nothing && opts.on_response(status, resp_headers, model)
                    if status < 200 || status >= 300
                        body_text = read_error_body(io)
                        return (:http_error, status, body_text, resp_headers)
                    end
                    reason = _consume_mistral_stream(s, io, model, opts, partial, started)
                    return (:ok, reason)
                end
            catch err
                is_aborted(opts.signal) && return (:aborted, err)
                return (:exception, err)
            end
            if outcome[1] === :ok
                reason = outcome[2] === nothing ? "stop" : String(outcome[2])
                stop_reason = _mistral_stop_reason(reason, partial)
                if stop_reason == "error" && partial.error_message === nothing
                    partial.error_message = "Provider returned finish_reason=$(reason)"
                end
                apply_cost!(partial.usage, model.cost)
                partial.duration_ms = _duration_ms(start_ns)
                if stop_reason == "error"
                    partial.stop_reason = "error"
                    @error "provider request failed" _group=LOG_TAG model=model.id error=partial.error_message
                    push_event!(s, ErrorEvent("error", partial))
                else
                    partial.stop_reason = stop_reason
                    push_event!(s, DoneEvent(stop_reason, partial))
                end
                return
            elseif outcome[1] === :aborted
                partial.stop_reason = "aborted"
                partial.error_message = "Request aborted"
                partial.duration_ms = _duration_ms(start_ns)
                push_event!(s, ErrorEvent("aborted", partial))
                return
            elseif outcome[1] === :http_error
                status, body_text, resp_headers = outcome[2], outcome[3], outcome[4]
                body_text = strip(body_text)
                truncated = first(body_text, MISTRAL_MAX_ERROR_BODY_CHARS)
                last_error = "Mistral API error ($(status)): $(truncated)"
                if should_provider_retry(status) && attempt <= max_retries && !started[]
                    wait_ms = something(retry_after_ms(resp_headers; cap_ms=opts.max_retry_delay_ms),
                                        backoff_ms(attempt; cap_ms=opts.max_retry_delay_ms))
                    @warn "provider HTTP retry" _group=LOG_TAG status=status attempt=attempt
                    if sleep_abortable(wait_ms / 1000, opts.signal)
                        partial.stop_reason = "aborted"
                        partial.error_message = "Request aborted"
                        partial.duration_ms = _duration_ms(start_ns)
                        push_event!(s, ErrorEvent("aborted", partial))
                        return
                    end
                    continue
                end
            else
                last_error = sprint(showerror, outcome[2])
                if attempt <= max_retries && !started[]
                    wait_ms = backoff_ms(attempt; cap_ms=opts.max_retry_delay_ms)
                    @warn "provider connection retry" _group=LOG_TAG attempt=attempt
                    if sleep_abortable(wait_ms / 1000, opts.signal)
                        partial.stop_reason = "aborted"
                        partial.error_message = "Request aborted"
                        partial.duration_ms = _duration_ms(start_ns)
                        push_event!(s, ErrorEvent("aborted", partial))
                        return
                    end
                    continue
                end
            end
            partial.stop_reason = "error"
            partial.error_message = something(last_error, "Provider request failed")
            partial.duration_ms = _duration_ms(start_ns)
            @error "provider request failed" _group=LOG_TAG model=model.id error=partial.error_message
            push_event!(s, ErrorEvent("error", partial))
            return
        end
    end
end
