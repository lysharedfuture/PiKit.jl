"""
Root conversation id (ownerless conversation).
"""
const ROOT_CONVERSATION_ID = 1

"""
Mutable stored value and revision of one durable document.
"""
mutable struct DocumentState
    version::Int
    value::Any
end

"""
    DocumentDef(kind, scope, key; version=1, migrate=nothing)

Declares one durable document family. `migrate(old_value, old_version)` returns
the value for `version`.
"""
struct DocumentDef
    kind::String
    scope::String
    key::String
    version::Int
    migrate::Union{Nothing,Function}
end
DocumentDef(kind, scope, key; version::Int=1, migrate=nothing) =
    DocumentDef(String(kind), String(scope), String(key), version, migrate)

"""
Persisted conversation metadata.
"""
struct ConversationRecord
    id::Int
    parent_conversation::Union{Nothing,Int}
    parent_entry::Union{Nothing,Int}
    owner_task::Union{Nothing,Int}
    extra::Dict{String,Any}
end

"""
Immutable transcript entry record.
"""
struct EntryRecord
    id::Int
    conversation_id::Int
    kind::String
    model::Any
    data::Any
    head::Union{Nothing,Int}
    edits::Vector{Dict{String,Any}}
    by_task_id::Union{Nothing,Int}
    extra::Dict{String,Any}
end

"""
Persisted submission with optional request-idempotency key.
"""
struct SubmissionRecord
    id::Int
    conversation_id::Int
    request_id::Union{Nothing,String}
    status::String
    task_id::Union{Nothing,Int}
    extra::Dict{String,Any}
end

"""
Durable task state machine record.
"""
mutable struct TaskRecord
    id::Int
    conversation_id::Int
    kind::String
    state::String
    phase::String
    params::Dict{String,Any}
    checkpoint::Dict{String,Any}
    intent::Dict{String,Any}
    result::Any
    error::Union{Nothing,String}
    attempts::Int
    restart_limit::Int
    until_ms::Union{Nothing,Int}
    extra::Dict{String,Any}
end

"""
In-memory durable session state backed by a [`Storage`](@ref).
"""
mutable struct Session
    store::Storage
    conversations::Dict{Int,ConversationRecord}
    entries::Dict{Int,EntryRecord}
    leaves::Dict{Int,Union{Nothing,Int}}
    submissions::Dict{Int,SubmissionRecord}
    tasks::Dict{Int,TaskRecord}
    documents::Dict{String,DocumentState}
    seq::Int
    next_id::Int
    request_index::Dict{String,Int}
    handlers::Dict{String,Function}
    tools::Dict{String,PiAgentCore.Tool}
    poisoned::Bool
    closed::Bool
    read_only::Bool
    fsync::Bool
    lock_forced::Bool
end

"""
Durable harness wrapping a [`Session`](@ref) plus handlers and tools.
"""
mutable struct Harness
    session::Session
end

document_key(d::DocumentDef) = string(d.kind, "|", d.scope, "|", d.key)

"""Error raised for read-only durable stores or poisoned sessions.Error raised for read-only or poisoned durable sessions.
"""
struct DurableError <: Exception
    message::String
end
Base.showerror(io::IO, e::DurableError) = print(io, e.message)
