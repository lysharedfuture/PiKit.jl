const LOG_TAG = "durable_tasks"

function _task_payload(t::TaskRecord)
    return Dict{String,Any}(
        "id" => t.id, "conversationId" => t.conversation_id, "kind" => t.kind,
        "state" => t.state, "phase" => t.phase, "params" => t.params,
        "checkpoint" => t.checkpoint, "intent" => t.intent, "result" => t.result,
        "error" => t.error, "attempts" => t.attempts, "restartLimit" => t.restart_limit,
        "untilMs" => t.until_ms, "extra" => t.extra)
end

"""
Create a pending task and commit it.
"""
function create_task!(s::Session, conversation_id::Int, kind::AbstractString,
                      params::AbstractDict=Dict{String,Any}(); restart_limit::Int=5)
    id = alloc_id!(s)
    t = TaskRecord(id, conversation_id, String(kind), "pending", "pending",
                   Dict{String,Any}(String(k) => v for (k, v) in params),
                   Dict{String,Any}(), Dict{String,Any}(),
                   nothing, nothing, 0, restart_limit, nothing, Dict{String,Any}())
    commit_writes!(s, [Dict{String,Any}("kind" => "task", "payload" => _task_payload(t))])
    return s.tasks[id]
end

function _copy_task!(dst::TaskRecord, src::TaskRecord)
    dst.state = src.state; dst.phase = src.phase; dst.params = src.params
    dst.checkpoint = src.checkpoint; dst.intent = src.intent; dst.result = src.result
    dst.error = src.error; dst.attempts = src.attempts; dst.restart_limit = src.restart_limit
    dst.until_ms = src.until_ms; dst.extra = src.extra
    return dst
end

"""
Commit the current task record and keep the in-memory reference updated.
"""
function save_task!(s::Session, t::TaskRecord)
    commit_writes!(s, [Dict{String,Any}("kind" => "task", "payload" => _task_payload(t))])
    stored = get(s.tasks, t.id, nothing)
    stored === nothing || stored === t || _copy_task!(t, stored)
    return t
end

function _terminal!(s::Session, t::TaskRecord, state::String; result=nothing, error=nothing)
    t.state = state
    t.phase = "terminal"
    t.result = result
    t.error = error
    save_task!(s, t)
    return t
end

"""
Run one task handler and commit its resulting state.
"""
function step_task!(s::Session, t::TaskRecord)
    handler = get(s.handlers, t.kind, nothing)
    handler === nothing && return _terminal!(s, t, "failed"; error="no handler for task kind $(t.kind)")
    t.state = "running"
    t.phase = "running"
    save_task!(s, t)
    try
        handler(s, t)
    catch err
        @error "durable task handler failed" _group=LOG_TAG task=t.id kind=t.kind exception=(err, catch_backtrace())
        t.state in ("done", "failed", "aborted", "orphaned") ||
            _terminal!(s, t, "failed"; error=sprint(showerror, err))
    end
    return t
end

"""
Put a task to sleep until the given millisecond timestamp.
"""
function sleep_task!(s::Session, t::TaskRecord, until_ms::Int)
    t.state = "waiting"
    t.phase = "sleep"
    t.until_ms = until_ms
    return save_task!(s, t)
end

"""
Mark a task aborted without running its handler.
"""
function abort_task!(s::Session, t::TaskRecord; reason::String="aborted")
    return _terminal!(s, t, "aborted"; error=reason)
end

"""
Resume non-terminal tasks; skipped sleeping and orphaned tasks are handled explicitly.
"""
function resume!(h::Harness; run::Bool=true)
    s = h.session
    s.closed && throw(DurableError("durable session is closed"))
    s.read_only && throw(DurableError("durable store is read-only"))
    pending = sort([t for t in values(s.tasks) if !(t.state in ("done", "failed", "aborted", "orphaned"))]; by=t -> t.id)
    for t in pending
        if !haskey(s.conversations, t.conversation_id)
            _terminal!(s, t, "orphaned"; error="conversation $(t.conversation_id) is missing")
            continue
        end
        if t.state == "waiting" && t.until_ms !== nothing && time_millis() < t.until_ms
            continue
        end
        if t.attempts >= t.restart_limit
            _terminal!(s, t, "failed"; error="restart limit $(t.restart_limit) exceeded")
            continue
        end
        t.attempts += 1
        save_task!(s, t)
        run && step_task!(s, t)
    end
    return pending
end

"""
Run pending/running/due tasks until none remain or progress stops.
"""
function run_pending!(h::Harness)
    s = h.session
    steps = 0
    while steps < 10_000
        candidates = sort([t for t in values(s.tasks) if t.state in ("pending", "running", "waiting")]; by=t -> t.id)
        isempty(candidates) && break
        t = candidates[1]
        t.state == "waiting" && t.until_ms !== nothing && time_millis() < t.until_ms && break
        step_task!(s, t)
        steps += 1
    end
    return steps
end

"""
Return the effective replay policy for a tool task.
"""
function tool_replay(t::TaskRecord)
    r = get(t.checkpoint, "replay", get(t.intent, "replay", "never"))
    return Symbol(r)
end

"""
Execute a durable tool task with intent/result checkpoints and replay semantics.
"""
function execute_tool_task!(s::Session, t::TaskRecord;
                            execute::Union{Nothing,Function}=nothing)
    args = get(t.intent, "args", get(t.params, "args", Dict{String,Any}()))
    name = String(get(t.intent, "tool", get(t.params, "tool", "")))
    tool = get(s.tools, name, nothing)
    replay = Symbol(get(t.checkpoint, "replay", get(t.intent, "replay",
        get(t.params, "replay", tool isa PiAgentCore.Tool ? string(tool.replay) : "never"))))
    if haskey(t.checkpoint, "result")
        return _terminal!(s, t, "done"; result=t.checkpoint["result"])
    end
    if tool !== nothing && !isempty(tool.parameters)
        try
            PiAISDK.validate_arguments(tool.parameters, args)
        catch err
            return _terminal!(s, t, "failed"; error="invalid tool arguments: $(sprint(showerror, err))")
        end
    end
    if !isempty(t.intent) && replay == :never
        return _terminal!(s, t, "failed";
            error="tool $name outcome is unknown after restart; replay=never forbids rerun")
    end
    if isempty(t.intent)
        t.intent = Dict{String,Any}("tool" => name, "args" => args, "replay" => String(replay))
        t.phase = "intent"
        save_task!(s, t)
        _crash_point("after_intent")
    end
    _crash_point("during_tool")
    fn = execute === nothing ? tool : execute
    fn === nothing && return _terminal!(s, t, "failed"; error="unknown tool $name")
    value = try
        if fn isa PiAgentCore.Tool
            result = fn.execute("", args, nothing, nothing)
            if result isa PiAgentCore.ToolResult
                Dict{String,Any}("content" => [PiAISDK.to_json(c) for c in result.content],
                                 "isError" => result.is_error,
                                 "details" => result.details,
                                 "structuredContent" => result.structured_content,
                                 "usage" => result.usage === nothing ? nothing : PiAISDK.usage_to_json(result.usage))
            else
                Dict{String,Any}("value" => result)
            end
        else
            fn(args)
        end
    catch err
        return _terminal!(s, t, "failed"; error=sprint(showerror, err))
    end
    t.checkpoint["result"] = value isa Dict ? value : Dict{String,Any}("value" => value)
    return _terminal!(s, t, "done"; result=t.checkpoint["result"])
end

"""
Poll a deferred provider result up to `max_attempts`, cancelling on exhaustion.
"""
function poll_deferred!(provider::Function, handle, model; max_attempts::Int=5,
                        cancel::Union{Nothing,Function}=nothing)
    last_error = nothing
    for attempt in 1:max_attempts
        try
            result = provider(model, handle)
            return (status="done", result=result)
        catch err
            last_error = err
            attempt < max_attempts && sleep(min(0.05 * attempt, 0.5))
        end
    end
    cancel === nothing || try cancel(model, handle) catch err
        @warn "deferred cancel failed" _group=LOG_TAG exception=(err, catch_backtrace())
    end
    return (status="failed", error=sprint(showerror, last_error))
end
