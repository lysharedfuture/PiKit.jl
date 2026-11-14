const LOG_TAG = "durable_session"

function _max_ids(commits)
    max_id = 0
    max_seq = 0
    for commit in commits
        max_seq = max(max_seq, Int(get(commit, "seq", 0)))
        for w in get(commit, "writes", Any[])
            p = get(w, "payload", nothing)
            p isa AbstractDict || continue
            id = get(p, "id", nothing)
            id isa Integer && (max_id = max(max_id, Int(id)))
        end
    end
    return max_id, max_seq
end

function _new_session(store::Storage; read_only::Bool=false, fsync::Bool=false, force_unlock::Bool=false)
    max_id, max_seq = _max_ids(store.commits)
    s = Session(store, Dict{Int,ConversationRecord}(), Dict{Int,EntryRecord}(),
                Dict{Int,Union{Nothing,Int}}(),
                Dict{Int,SubmissionRecord}(), Dict{Int,TaskRecord}(),
                Dict{String,DocumentState}(), max_seq, max_id + 1,
                Dict{String,Int}(), Dict{String,Function}(), Dict{String,PiAgentCore.Tool}(),
                false, false, read_only, fsync, force_unlock)
    for commit in store.commits
        for w in get(commit, "writes", Any[])
            _apply_write!(s, w)
        end
    end
    haskey(s.conversations, ROOT_CONVERSATION_ID) ||
        _put_record!(s, "conversation", Dict{String,Any}("id" => ROOT_CONVERSATION_ID,
            "parentConversation" => nothing, "parentEntry" => nothing,
            "ownerTask" => nothing, "extra" => Dict{String,Any}()))
    return s
end

function _conv_record(p)
    return ConversationRecord(Int(p["id"]), get(p, "parentConversation", nothing),
        get(p, "parentEntry", nothing), get(p, "ownerTask", nothing),
        Dict{String,Any}(get(p, "extra", Dict{String,Any}())))
end

function _entry_record(p)
    edits = Dict{String,Any}[Dict{String,Any}(String(k) => v for (k, v) in e)
                             for e in get(p, "edits", Any[]) if e isa AbstractDict]
    return EntryRecord(Int(p["id"]), Int(p["conversationId"]), String(p["kind"]),
        get(p, "model", nothing), get(p, "data", nothing),
        get(p, "head", nothing), edits, get(p, "byTaskId", nothing),
        Dict{String,Any}(get(p, "extra", Dict{String,Any}())))
end

function _task_record(p)
    return TaskRecord(Int(p["id"]), Int(p["conversationId"]), String(p["kind"]),
        String(get(p, "state", "pending")), String(get(p, "phase", "pending")),
        Dict{String,Any}(get(p, "params", Dict{String,Any}())),
        Dict{String,Any}(get(p, "checkpoint", Dict{String,Any}())),
        Dict{String,Any}(get(p, "intent", Dict{String,Any}())),
        get(p, "result", nothing), get(p, "error", nothing),
        Int(get(p, "attempts", 0)), Int(get(p, "restartLimit", 5)),
        get(p, "untilMs", nothing), Dict{String,Any}(get(p, "extra", Dict{String,Any}())))
end

function _apply_write!(s::Session, w)
    kind = String(get(w, "kind", ""))
    p = get(w, "payload", nothing)
    p isa AbstractDict || return nothing
    if kind == "conversation"
        _put_record!(s, "conversation", p)
    elseif kind == "entry"
        _put_record!(s, "entry", p)
    elseif kind == "submission"
        _put_record!(s, "submission", p)
    elseif kind == "task"
        _put_record!(s, "task", p)
    elseif kind == "document"
        key = String(get(p, "key", ""))
        isempty(key) || (s.documents[key] = DocumentState(Int(get(p, "version", 1)), get(p, "value", nothing)))
    end
    return nothing
end

function _put_record!(s::Session, kind::String, payload)
    id = Int(get(payload, "id", 0))
    id > 0 && (s.next_id = max(s.next_id, id + 1))
    if kind == "conversation"
        s.conversations[id] = _conv_record(payload)
    elseif kind == "entry"
        e = _entry_record(payload)
        s.entries[id] = e
        s.leaves[e.conversation_id] = id
    elseif kind == "submission"
        sub = SubmissionRecord(id, Int(get(payload, "conversationId", ROOT_CONVERSATION_ID)),
            get(payload, "requestId", nothing), String(get(payload, "status", "pending")),
            get(payload, "taskId", nothing),
            Dict{String,Any}(get(payload, "extra", Dict{String,Any}())))
        s.submissions[id] = sub
        sub.request_id !== nothing && (s.request_index[sub.request_id] = id)
    elseif kind == "task"
        s.tasks[id] = _task_record(payload)
    end
    return nothing
end

function alloc_id!(s::Session)
    id = s.next_id
    s.next_id += 1
    return id
end

function _check_writable(s::Session)
    s.closed && throw(DurableError("durable session is closed"))
    s.read_only && throw(DurableError("durable store is read-only"))
    s.poisoned && throw(DurableError("durable session is poisoned; reopen the store"))
    return nothing
end

function commit_writes!(s::Session, writes::Vector{Dict{String,Any}}; deferred::Bool=false)
    _check_writable(s)
    isempty(writes) && return nothing
    s.seq += 1
    seq = s.seq
    for w in writes
        p = get(w, "payload", nothing)
        p isa AbstractDict && get(w, "kind", "") in ("task", "document") && (p["seq"] = seq)
    end
    try
        commit!(s.store, seq, writes; deferred=deferred)
    catch err
        s.poisoned = true
        @error "durable commit failed; session poisoned" _group=LOG_TAG exception=(err, catch_backtrace())
        rethrow()
    end
    for w in writes
        _apply_write!(s, w)
    end
    if deferred
        _crash_point("deferred_visible")
    end
    return nothing
end

"""
Apply and commit a deferred progress write; only `pi.live` documents are allowed.
"""
function commit_deferred!(s::Session, writes::Vector{Dict{String,Any}})
    _check_writable(s)
    isempty(writes) && return nothing
    for w in writes
        get(w, "kind", "") == "document" || throw(DurableError("deferred commits may only write progress documents"))
        key = String(get(get(w, "payload", Dict{String,Any}()), "key", ""))
        startswith(key, "pi.live|") || throw(DurableError("deferred commits may only write pi.live documents"))
    end
    s.seq += 1
    for w in writes
        _apply_write!(s, w)
    end
    _crash_point("deferred_visible")
    try
        commit!(s.store, s.seq, writes; deferred=true)
    catch err
        s.poisoned = true
        @error "deferred durable commit failed" _group=LOG_TAG exception=(err, catch_backtrace())
        rethrow()
    end
    return nothing
end

function _record_write!(s::Session, kind::String, payload::Dict{String,Any}; deferred::Bool=false)
    payload["id"] = Int(get(payload, "id", alloc_id!(s)))
    commit_writes!(s, [Dict{String,Any}("kind" => kind, "payload" => payload)]; deferred=deferred)
    return Int(payload["id"])
end

"""
Create a conversation, optionally forked at an entry.
"""
function create_conversation!(s::Session; parent::Union{Nothing,Int}=nothing,
                              at_entry::Union{Nothing,Int}=nothing,
                              owner_task::Union{Nothing,Int}=nothing)
    id = alloc_id!(s)
    _record_write!(s, "conversation", Dict{String,Any}(
        "id" => id, "parentConversation" => parent, "parentEntry" => at_entry,
        "ownerTask" => owner_task, "extra" => Dict{String,Any}()))
    return id
end

function _entry_chain(s::Session, conversation_id::Int, leaf::Union{Nothing,Int})
    chain = EntryRecord[]
    current = leaf
    seen = Set{Int}()
    while current !== nothing && !(current in seen)
        push!(seen, current)
        e = get(s.entries, current, nothing)
        e === nothing && break
        e.conversation_id == conversation_id || break
        push!(chain, e)
        current = e.head
    end
    reverse!(chain)
    return chain
end

"""
Fork a conversation at `at_entry`, copying entries with fresh ids.
"""
function fork_conversation!(s::Session, conversation_id::Int, at_entry::Int)
    haskey(s.conversations, conversation_id) || throw(DurableError("unknown conversation $conversation_id"))
    haskey(s.entries, at_entry) || throw(DurableError("unknown entry $at_entry"))
    src = _entry_chain(s, conversation_id, at_entry)
    new_id = alloc_id!(s)
    writes = Dict{String,Any}[Dict{String,Any}("kind" => "conversation", "payload" => Dict{String,Any}(
        "id" => new_id, "parentConversation" => conversation_id, "parentEntry" => at_entry,
        "ownerTask" => nothing, "extra" => Dict{String,Any}()))]
    prev_new = nothing
    for e in src
        nid = alloc_id!(s)
        push!(writes, Dict{String,Any}("kind" => "entry", "payload" => Dict{String,Any}(
            "id" => nid, "conversationId" => new_id, "kind" => e.kind,
            "model" => e.model, "data" => e.data, "head" => prev_new,
            "edits" => e.edits, "byTaskId" => e.by_task_id, "extra" => e.extra)))
        prev_new = nid
    end
    commit_writes!(s, writes)
    return new_id
end

"""
Append an immutable entry to a conversation.
"""
function append_entry!(s::Session, conversation_id::Int, kind::AbstractString, data; model=nothing,
                       by_task_id=nothing, head=nothing)
    haskey(s.conversations, conversation_id) || throw(DurableError("unknown conversation $conversation_id"))
    head === nothing && (head = get(s.leaves, conversation_id, nothing))
    id = alloc_id!(s)
    _record_write!(s, "entry", Dict{String,Any}(
        "id" => id, "conversationId" => conversation_id, "kind" => String(kind),
        "model" => model, "data" => data, "head" => head, "edits" => Any[],
        "byTaskId" => by_task_id, "extra" => Dict{String,Any}()))
    s.leaves[conversation_id] = id
    return id
end

"""
Create an idempotent submission; the same request id returns the existing id.
"""
function submit!(s::Session, conversation_id::Int, request::AbstractDict;
                 request_id::Union{Nothing,String}=nothing)
    if request_id !== nothing && haskey(s.request_index, request_id)
        return s.request_index[request_id]
    end
    id = alloc_id!(s)
    _record_write!(s, "submission", Dict{String,Any}(
        "id" => id, "conversationId" => conversation_id, "requestId" => request_id,
        "status" => "pending", "taskId" => nothing,
        "extra" => Dict{String,Any}("request" => Dict{String,Any}(String(k) => v for (k,v) in request))))
    return id
end

"""
Return the active branch entries for a conversation.
"""
function conversation_entries(s::Session, conversation_id::Int; leaf=nothing)
    leaf === nothing && (leaf = get(s.leaves, conversation_id, nothing))
    return _entry_chain(s, conversation_id, leaf)
end
"""
Return a conversation record or `nothing`.
"""
conversation(s::Session, id::Int) = get(s.conversations, id, nothing)
"""
Return an entry record or `nothing`.
"""
entry(s::Session, id::Int) = get(s.entries, id, nothing)
"""
Return a task record or `nothing`.
"""
task(s::Session, id::Int) = get(s.tasks, id, nothing)
"""
Return a submission record or `nothing`.
"""
submission(s::Session, id::Int) = get(s.submissions, id, nothing)

"""
Close a harness without writing task terminal outcomes.
"""
function close!(h::Harness)
    s = h.session
    s.closed || close_store!(s.store)
    s.closed = true
    return nothing
end
