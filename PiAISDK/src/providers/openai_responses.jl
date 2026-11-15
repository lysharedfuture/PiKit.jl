const LOG_TAG = "ai_provider_openai_responses"

function _responses_content(msg::UserMessage)
    if msg.content isa AbstractString
        return Any[Dict{String,Any}("type" => "input_text", "text" => String(msg.content))]
    end
    parts = Any[]
    for c in msg.content
        if c isa TextContent
            push!(parts, Dict{String,Any}("type" => "input_text", "text" => c.text))
        elseif c isa ImageContent
            push!(parts, Dict{String,Any}("type" => "input_image", "detail" => "auto",
                "image_url" => "data:$(c.mime_type);base64,$(c.data)"))
        end
    end
    return parts
end

function _responses_input(messages)
    input = Any[]
    instructions = String[]
    for (idx, m) in enumerate(messages)
        if m isa SystemMessage
            text = system_text(m)
            isempty(text) || push!(instructions, text)
        elseif m isa UserMessage
            content = _responses_content(m)
            isempty(content) || push!(input, Dict{String,Any}("role" => "user", "content" => content))
        elseif m isa AssistantMessage
            text = content_text(m.content)
            if !isempty(text)
                push!(input, Dict{String,Any}(
                    "type" => "message", "role" => "assistant", "status" => "completed",
                    "id" => "msg_pi_$(idx)",
                    "content" => Any[Dict{String,Any}("type" => "output_text", "text" => text,
                                                      "annotations" => Any[])]))
            end
            for c in m.content
                c isa ToolCall || continue
                push!(input, Dict{String,Any}(
                    "type" => "function_call", "call_id" => c.id, "name" => c.name,
                    "arguments" => json_write(c.arguments)))
            end
        elseif m isa ToolResultMessage
            push!(input, Dict{String,Any}(
                "type" => "function_call_output", "call_id" => m.tool_call_id,
                "output" => content_text(m.content)))
        end
    end
    return input, instructions
end

function _responses_tools(tools, model)
    out = Any[]
    for t in tools
        grammar = grammar_tool(t, model)
        if grammar !== nothing
            push!(out, Dict{String,Any}(
                "type" => "custom",
                "name" => _tool_name(t),
                "description" => String(t isa ToolDeclaration ? t.description : get(t, "description", "")),
                "format" => Dict{String,Any}(
                    "type" => "grammar",
                    "grammar" => Dict{String,Any}("syntax" => grammar.syntax,
                                                 "definition" => grammar.definition))))
            continue
        end
        params, strict = strict_tool_parameters(t, model)
        tool = Dict{String,Any}(
            "type" => "function",
            "name" => _tool_name(t),
            "description" => String(t isa ToolDeclaration ? t.description : get(t, "description", "")),
            "parameters" => params,
        )
        _compat(model, "supportsStrictMode", true) !== false &&
            (tool["strict"] = strict === nothing ? false : strict)
        push!(out, tool)
    end
    return out
end

_compat_lookup(t, key, default) = get(t, key, default)

function build_responses_body(model::Model, ctx::LLMContext, opts::StreamOptions)
    input, instructions = _responses_input(ctx.messages)
    body = Dict{String,Any}(
        "model" => model.id,
        "input" => input,
        "stream" => true,
        "store" => false,
    )
    isempty(instructions) || (body["instructions"] = join(instructions, "\n\n"))
    tools = current_tools(ctx.messages)
    if !isempty(tools) || _message_has_tool_history(ctx.messages)
        body["tools"] = _responses_tools(tools, model)
        isempty(tools) || (body["tool_choice"] = "auto")
    end
    max_tokens = something(opts.max_tokens, model.max_tokens)
    body["max_output_tokens"] = max(16, max_tokens)
    opts.temperature === nothing || (body["temperature"] = opts.temperature)
    retention = cache_mode(opts)
    if retention != "none" && opts.session_id !== nothing &&
       !_compat(model, "omitPromptCacheKey", false)
        body["prompt_cache_key"] = first(String(opts.session_id), 64)
        if retention == "long" && _compat(model, "supportsLongCacheRetention", false) &&
           !_compat(model, "omitPromptCacheRetention", false)
            body["prompt_cache_retention"] = "24h"
        end
    end
    reasoning = something(opts.reasoning, "off")
    if reasoning != "off" && model.reasoning && _compat(model, "supportsReasoningEffort", true)
        body["reasoning"] = Dict{String,Any}("effort" => reasoning == "max" ? "high" : reasoning)
    end
    _compat(model, "supportsTemperature", true) || delete!(body, "temperature")
    merge_sampling_params!(body, opts)
    return body
end

mutable struct ResponsesSlot
    kind::Symbol
    content_index::Int
    tool_id::String
    tool_name::String
    buffer::IOBuffer
end

function _responses_slot!(s, partial, output_index, item)
    kind = String(get(item, "type", ""))
    if kind == "reasoning"
        push!(partial.content, ThinkingContent("", nothing, false))
        idx = length(partial.content)
        push_event!(s, ThinkingStartEvent(idx, partial))
        return ResponsesSlot(:thinking, idx, "", "", IOBuffer())
    elseif kind == "message"
        push!(partial.content, TextContent("", nothing))
        idx = length(partial.content)
        push_event!(s, TextStartEvent(idx, partial))
        return ResponsesSlot(:text, idx, "", "", IOBuffer())
    elseif kind == "function_call"
        id = String(get(item, "call_id", get(item, "id", "")))
        name = String(get(item, "name", ""))
        push!(partial.content, ToolCall(id, name, Dict{String,Any}()))
        idx = length(partial.content)
        push_event!(s, ToolCallStartEvent(idx, partial))
        return ResponsesSlot(:tool, idx, id, name, IOBuffer())
    end
    return nothing
end

function _responses_append_text!(partial, slot, delta)
    old = partial.content[slot.content_index]::TextContent
    partial.content[slot.content_index] = TextContent(old.text * delta, old.text_signature)
end

function _responses_append_thinking!(partial, slot, delta)
    old = partial.content[slot.content_index]::ThinkingContent
    partial.content[slot.content_index] = ThinkingContent(old.thinking * delta, old.thinking_signature, old.redacted)
end

function _responses_finish_text!(s, partial, slot, item)
    if item !== nothing
        content = get(item, "content", Any[])
        text = join([String(get(part, "text", "")) for part in content], "")
        isempty(text) || (partial.content[slot.content_index] = TextContent(text, nothing))
    end
    block = partial.content[slot.content_index]::TextContent
    push_event!(s, TextEndEvent(slot.content_index, block.text, partial))
    return nothing
end

function _responses_finish_thinking!(s, partial, slot, item)
    if item !== nothing
        summary = get(item, "summary", Any[])
        content = get(item, "content", Any[])
        text = join([String(get(p, "text", "")) for p in summary], "\n\n")
        isempty(text) && (text = join([String(get(p, "text", "")) for p in content], "\n\n"))
        isempty(text) || (partial.content[slot.content_index] = ThinkingContent(text, json_write(item), false))
    end
    block = partial.content[slot.content_index]::ThinkingContent
    push_event!(s, ThinkingEndEvent(slot.content_index, block.thinking, partial))
    return nothing
end

function _responses_finish_tool!(s, partial, slot, item)
    args_text = item !== nothing && haskey(item, "arguments") ?
                String(item["arguments"]) : String(take!(slot.buffer))
    args, err = _salvage_arguments(args_text)
    call = ToolCall(slot.tool_id, slot.tool_name, args; arguments_error=err)
    partial.content[slot.content_index] = call
    push_event!(s, ToolCallEndEvent(slot.content_index, call, partial))
    return nothing
end

function _responses_usage!(partial, response)
    usage = get(response, "usage", nothing)
    usage isa AbstractDict || return
    u = partial.usage
    cached = 0
    details = get(usage, "input_tokens_details", nothing)
    details isa AbstractDict && (cached = Int(get(details, "cached_tokens", 0)))
    u.cache_read = cached
    u.input = max(0, Int(get(usage, "input_tokens", 0)) - cached)
    u.output = Int(get(usage, "output_tokens", 0))
    odetails = get(usage, "output_tokens_details", nothing)
    odetails isa AbstractDict && (u.reasoning = Int(get(odetails, "reasoning_tokens", 0)))
    u.total_tokens = Int(get(usage, "total_tokens", u.input + u.cache_read + u.output))
    return nothing
end

function _responses_apply_terminal!(partial, status, response)
    incomplete = get(response, "incomplete_details", nothing)
    reason = incomplete isa AbstractDict ? String(get(incomplete, "reason", "")) : ""
    if status == "failed"
        err = get(response, "error", nothing)
        partial.stop_reason = "error"
        partial.error_message = err isa AbstractDict ? String(get(err, "message", "Response failed")) : "Response failed"
        return "error"
    end
    stop = if status == "incomplete"
        reason == "max_output_tokens" ? "length" : "error"
    else
        "stop"
    end
    if stop == "error"
        partial.error_message = "Response incomplete: $(reason)"
    end
    return stop
end

function _consume_responses_stream(s, io, model, opts, partial, started::Ref{Bool})
    slots = Dict{Int,ResponsesSlot}()
    status = Ref("completed")
    response = Ref{Any}(nothing)
    foreach_sse(io; signal=opts.signal) do ev
        is_aborted(opts.signal) && return
        data = ev.data
        data == "[DONE]" && return
        event = try
            json_parse(data)
        catch err
            @debug "bad Responses SSE JSON" _group=LOG_TAG exception=(err, catch_backtrace())
            return
        end
        event isa AbstractDict || return
        opts.on_provider_stream_event !== nothing &&
            try opts.on_provider_stream_event(event, model) catch err
                @debug "provider stream observer failed" _group=LOG_TAG exception=(err, catch_backtrace())
            end
        typ = String(get(event, "type", ""))
        output_index = Int(get(event, "output_index", 0))
        if typ == "response.output_item.added"
            item = get(event, "item", Dict{String,Any}())
            slot = _responses_slot!(s, partial, output_index, item)
            slot === nothing || (slots[output_index] = slot)
        elseif typ == "response.output_text.delta" || typ == "response.refusal.delta"
            slot = get(slots, output_index, nothing)
            (slot === nothing || slot.kind != :text) && return
            delta = String(get(event, "delta", ""))
            isempty(delta) && return
            started[] || (started[] = true)
            _responses_append_text!(partial, slot, delta)
            push_event!(s, TextDeltaEvent(slot.content_index, delta, partial))
        elseif typ == "response.reasoning_summary_text.delta" || typ == "response.reasoning_text.delta"
            slot = get(slots, output_index, nothing)
            (slot === nothing || slot.kind != :thinking) && return
            delta = String(get(event, "delta", ""))
            isempty(delta) && return
            started[] || (started[] = true)
            _responses_append_thinking!(partial, slot, delta)
            push_event!(s, ThinkingDeltaEvent(slot.content_index, delta, partial))
        elseif typ == "response.reasoning_summary_part.done"
            slot = get(slots, output_index, nothing)
            (slot === nothing || slot.kind != :thinking) && return
            _responses_append_thinking!(partial, slot, "\n\n")
            push_event!(s, ThinkingDeltaEvent(slot.content_index, "\n\n", partial))
        elseif typ == "response.function_call_arguments.delta"
            slot = get(slots, output_index, nothing)
            (slot === nothing || slot.kind != :tool) && return
            delta = String(get(event, "delta", ""))
            write(slot.buffer, delta)
            started[] || (started[] = true)
            push_event!(s, ToolCallDeltaEvent(slot.content_index, delta, partial))
        elseif typ == "response.output_item.done"
            item = get(event, "item", Dict{String,Any}())
            slot = get(slots, output_index, nothing)
            slot === nothing && return
            if slot.kind == :thinking
                _responses_finish_thinking!(s, partial, slot, item)
            elseif slot.kind == :text
                _responses_finish_text!(s, partial, slot, item)
            elseif slot.kind == :tool
                _responses_finish_tool!(s, partial, slot, item)
            end
            delete!(slots, output_index)
        elseif typ == "response.completed" || typ == "response.incomplete"
            resp = get(event, "response", Dict{String,Any}())
            response[] = resp
            status[] = typ == "response.incomplete" ? "incomplete" : "completed"
            _responses_usage!(partial, resp)
        elseif typ == "response.failed"
            resp = get(event, "response", Dict{String,Any}())
            response[] = resp
            status[] = "failed"
        elseif typ == "error"
            msg = get(event, "message", nothing)
            partial.stop_reason = "error"
            partial.error_message = msg === nothing ? "Responses stream error" : String(msg)
            status[] = "failed"
        end
    end
    # close any slots that never received an output_item.done
    for (_, slot) in slots
        slot.kind == :text && _responses_finish_text!(s, partial, slot, nothing)
        slot.kind == :thinking && _responses_finish_thinking!(s, partial, slot, nothing)
        slot.kind == :tool && _responses_finish_tool!(s, partial, slot, nothing)
    end
    resp = response[]
    if resp === nothing
        return status[] == "failed" ? "error" : "stop"
    end
    return _responses_apply_terminal!(partial, status[], resp)
end

function _responses_stop_reason!(partial, stop)
    if stop == "stop" && any(c -> c isa ToolCall, partial.content)
        return "toolUse"
    end
    return stop
end

function stream_responses(model::Model, ctx::LLMContext, opts::StreamOptions;
                          url::String, extra_headers::Dict{String,String}=Dict{String,String}(),
                          bearer::Bool=true,
                          error_before_request::Union{Nothing,String}=nothing)
    return AssistantMessageEventStream() do s
        start_ns = time_ns()
        partial = empty_assistant(model)
        partial.thinking_level = opts.reasoning
        push_event!(s, StartEvent(partial))
        if error_before_request !== nothing
            partial.stop_reason = "error"
            partial.error_message = error_before_request
            partial.duration_ms = _duration_ms(start_ns)
            push_event!(s, ErrorEvent("error", partial))
            return
        end
        body = build_responses_body(model, ctx, opts)
        if opts.on_payload !== nothing
            replaced = opts.on_payload(body, model)
            replaced !== nothing && (body = replaced)
        end
        payload = json_write(body)
        defaults = Dict{String,String}(
            "content-type" => "application/json",
            "user-agent" => "pikit/0.1.0",
        )
        bearer && (defaults["authorization"] = "Bearer $(something(opts.api_key, ""))")
        if opts.auth_type == "oauth" || credential_type(model.provider) == "oauth"
            account_id = _chatgpt_account_id(something(opts.api_key, ""))
            account_id === nothing || (defaults["chatgpt-account-id"] = account_id)
            defaults["originator"] = "pikit"
        end
        headers = merged_headers(defaults, opts.headers)
        for (k, v) in extra_headers
            headers[k] = v
        end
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
                    return (:ok, _consume_responses_stream(s, io, model, opts, partial, started))
                end
            catch err
                is_aborted(opts.signal) && return (:aborted, err)
                return (:exception, err)
            end
            if outcome[1] === :ok
                stop = outcome[2] === nothing ? "stop" : String(outcome[2])
                stop = _responses_stop_reason!(partial, stop)
                apply_cost!(partial.usage, model.cost)
                partial.duration_ms = _duration_ms(start_ns)
                partial.stop_reason = stop
                if stop == "error"
                    push_event!(s, ErrorEvent("error", partial))
                else
                    push_event!(s, DoneEvent(stop, partial))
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
                        return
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

function _chatgpt_account_id(token::AbstractString)
    parts = split(token, '.')
    length(parts) < 2 && return nothing
    payload = replace(parts[2], '-' => '+', '_' => '/')
    payload *= repeat("=", (4 - length(payload) % 4) % 4)
    try
        data = json_parse(String(Base64.base64decode(payload)))
        account = data isa AbstractDict ? get(data, "chatgpt_account_id", nothing) : nothing
        return account isa AbstractString ? String(account) : nothing
    catch err
        @debug "unable to parse ChatGPT account id" _group=LOG_TAG exception=(err, catch_backtrace())
        return nothing
    end
end

function stream_openai_responses(model::Model, ctx::LLMContext, opts::StreamOptions)
    return stream_responses(model, ctx, opts;
        url=rstrip(model.base_url, '/') * "/responses")
end
