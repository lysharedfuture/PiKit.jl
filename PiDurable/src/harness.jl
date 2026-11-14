const LOG_TAG = "durable_harness"

"""
Open a durable harness from a path or a [`Storage`](@ref).
"""
function open_harness(path=nothing; fsync::Bool=false, read_only::Bool=false,
                      force_unlock::Bool=false, handlers=Dict{String,Function}(),
                      tools=Dict{String,PiAgentCore.Tool}())
    store = path isa Storage ? path : open_store(path; fsync=fsync, read_only=read_only,
                                                 force_unlock=force_unlock)
    s = _new_session(store; read_only=read_only, fsync=fsync, force_unlock=force_unlock)
    s.handlers = Dict{String,Function}("pi.generation" => generation_task!,
                                        "pi.compaction" => compaction_task!,
                                        "pi.tool" => execute_tool_task!)
    merge!(s.handlers, Dict{String,Function}(handlers))
    s.tools = Dict{String,PiAgentCore.Tool}(tools)
    return Harness(s)
end

"""
Register a task-kind handler on a harness.
"""
function register_handler!(h::Harness, kind::AbstractString, fn::Function)
    h.session.handlers[String(kind)] = fn
    return h
end

"""
Register a tool available to durable tool tasks.
"""
function register_tool!(h::Harness, tool::PiAgentCore.Tool)
    h.session.tools[tool.name] = tool
    return h
end

function _deferred_handle(raw::AbstractDict)
    return PiAISDK.DeferredHandle(String(get(raw, "provider", "")),
        String(get(raw, "modelId", "")), String(get(raw, "api", "")),
        String(get(raw, "id", "")); expires_at=get(raw, "expiresAt", nothing),
        poll_after_ms=get(raw, "pollAfterMs", nothing),
        data=Dict{String,Any}(get(raw, "data", Dict{String,Any}())))
end

"""
Built-in generation task: stream once, persist deferred handles and final messages.
"""
function generation_task!(s::Session, t::TaskRecord)
    if haskey(t.checkpoint, "deferred")
        raw = t.checkpoint["deferred"]
        handle = _deferred_handle(raw)
        fetch = get(t.params, "fetch", nothing)
        fetch === nothing && (fetch = PiAISDK.provider_fetch_deferred(handle.provider))
        cancel = get(t.params, "cancel", PiAISDK.provider_cancel_deferred(handle.provider))
        if fetch === nothing
            return _terminal!(s, t, "failed"; error="provider does not support deferred polling")
        end
        _crash_point("during_deferred_poll")
        outcome = poll_deferred!(fetch, handle, get(t.params, "model", nothing);
                                 max_attempts=Int(get(t.params, "deferredMaxAttempts", 5)),
                                 cancel=cancel)
        if outcome.status == "done"
            msg = outcome.result
            t.checkpoint["message"] = msg isa PiAISDK.AssistantMessage ? PiAISDK.message_to_json(msg) : msg
            return _terminal!(s, t, "done"; result=t.checkpoint["message"])
        end
        message = hasproperty(outcome, :error) ? outcome.error : "deferred polling failed"
        return _terminal!(s, t, "failed"; error=message)
    end
    model = get(t.params, "model", nothing)
    stream_fn = get(t.params, "stream", nothing)
    if stream_fn === nothing
        return _terminal!(s, t, "failed"; error="generation task requires params.stream")
    end
    t.phase = "generating"
    save_task!(s, t)
    _crash_point("during_generation")
    msg = try
        stream_fn()
    catch err
        return _terminal!(s, t, "failed"; error=sprint(showerror, err))
    end
    if msg isa PiAISDK.AssistantMessage && msg.stop_reason == "deferred"
        handle = msg.deferred
        handle === nothing && return _terminal!(s, t, "failed"; error="deferred response without handle")
        t.checkpoint["deferred"] = Dict{String,Any}(
            "provider" => handle.provider, "modelId" => handle.model_id, "api" => handle.api,
            "id" => handle.id, "expiresAt" => handle.expires_at,
            "pollAfterMs" => handle.poll_after_ms, "pollAt" => time_millis() + something(handle.poll_after_ms, 0))
        t.state = "waiting"
        t.until_ms = t.checkpoint["deferred"]["pollAt"]
        t.phase = "deferred"
        save_task!(s, t)
        return t
    end
    t.checkpoint["message"] = PiAISDK.message_to_json(msg)
    t.checkpoint["usage"] = PiAISDK.usage_to_json(msg.usage)
    return _terminal!(s, t, "done"; result=t.checkpoint["message"])
end

"""
Built-in compaction task with summary checkpoint reuse and details/usage persistence.
"""
function compaction_task!(s::Session, t::TaskRecord)
    if haskey(t.checkpoint, "summary")
        return _terminal!(s, t, "done"; result=t.checkpoint["summary"])
    end
    summarize = get(t.params, "summarize", nothing)
    summarize === nothing && return _terminal!(s, t, "failed"; error="compaction task requires params.summarize")
    t.phase = "summarizing"
    save_task!(s, t)
    try
        summary = summarize()
        t.checkpoint["summary"] = summary
        t.checkpoint["details"] = get(t.params, "details", Dict{String,Any}(
            "readFiles" => String[], "modifiedFiles" => String[]))
        t.checkpoint["usage"] = get(t.params, "usage", Dict{String,Any}())
        return _terminal!(s, t, "done"; result=summary)
    catch err
        return _terminal!(s, t, "failed"; error=sprint(showerror, err))
    end
end
