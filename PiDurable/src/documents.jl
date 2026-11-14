const LOG_TAG = "durable_documents"

"""
Built-in `pi.agent` document definition.
"""
const AGENT_DOC = DocumentDef("pi.agent", "conversation", "agent")
"""
Built-in `pi.provider` document definition.
"""
const PROVIDER_DOC = DocumentDef("pi.provider", "conversation", "provider")
"""
Built-in `pi.live` progress document definition.
"""
const LIVE_DOC = DocumentDef("pi.live", "conversation", "live")
"""
Built-in `pi.inbox` document definition.
"""
const INBOX_DOC = DocumentDef("pi.inbox", "conversation", "inbox")
"""
Built-in `pi.usage` document definition.
"""
const USAGE_DOC = DocumentDef("pi.usage", "conversation", "usage")

const BUILTIN_DOCS = Dict{String,DocumentDef}(
    d.kind => d for d in (AGENT_DOC, PROVIDER_DOC, LIVE_DOC, INBOX_DOC, USAGE_DOC)
)
"""
Return a built-in document definition by kind, or `nothing`.
"""
builtin_document(kind::AbstractString) = get(BUILTIN_DOCS, String(kind), nothing)

function _blank_document(d::DocumentDef)
    return d.kind == "pi.agent" ? Dict{String,Any}() :
           d.kind == "pi.provider" ? Dict{String,Any}() :
           d.kind == "pi.live" ? Dict{String,Any}() :
           d.kind == "pi.inbox" ? Dict{String,Any}("items" => Any[]) :
           Dict{String,Any}("total" => 0)
end

function _coerce_document(d::DocumentDef, state::Union{Nothing,DocumentState})
    state === nothing && return DocumentState(0, _blank_document(d))
    return DocumentState(state.version, deepcopy(state.value))
end

"""
Read a committed document as a `(version, value)` named tuple.
"""
function read_document(s::Session, d::DocumentDef)
    state = get(s.documents, document_key(d), nothing)
    coerced = _coerce_document(d, state)
    return (version=coerced.version, value=deepcopy(coerced.value))
end

"""
Draft transaction over one or more durable documents.
"""
mutable struct DocTransaction
    session::Session
    drafts::Dict{String,DocumentState}
    base_versions::Dict{String,Int}
    closed::Bool
end

"""
Start a document transaction bound to `session`.
"""
transaction(s::Session) = DocTransaction(s, Dict{String,DocumentState}(), Dict{String,Int}(), false)

function _tx_key(tx::DocTransaction, d::DocumentDef)
    key = document_key(d)
    if !haskey(tx.drafts, key)
        base = read_document(tx.session, d)
        tx.base_versions[key] = base.version
        tx.drafts[key] = DocumentState(base.version, deepcopy(base.value))
    end
    return key
end

function Base.read(tx::DocTransaction, d::DocumentDef)
    tx.closed && throw(ArgumentError("document transaction is closed"))
    key = _tx_key(tx, d)
    return (version=tx.drafts[key].version, value=deepcopy(tx.drafts[key].value))
end

function Base.write(tx::DocTransaction, d::DocumentDef, value)
    tx.closed && throw(ArgumentError("document transaction is closed"))
    key = _tx_key(tx, d)
    tx.drafts[key] = DocumentState(tx.drafts[key].version, deepcopy(value))
    return value
end

function commit!(tx::DocTransaction)
    tx.closed && throw(ArgumentError("document transaction is closed"))
    writes = Dict{String,Any}[]
    for (key, draft) in tx.drafts
        committed = get(tx.session.documents, key, nothing)
        current = committed === nothing ? 0 : committed.version
        expected = tx.base_versions[key]
        if current != expected
            tx.closed = true
            throw(DurableError("document $(key) version mismatch: draft $expected, store $current"))
        end
        draft.version = current + 1
        d = nothing
        for def in values(BUILTIN_DOCS)
            document_key(def) == key && (d = def; break)
        end
        if d !== nothing
            draft = _coerce_document(d, draft)
        end
        push!(writes, Dict{String,Any}("kind" => "document",
            "payload" => Dict{String,Any}("key" => key, "version" => draft.version,
                                          "value" => draft.value)))
    end
    tx.closed = true
    isempty(writes) || commit_writes!(tx.session, writes)
    return nothing
end

function rollback!(tx::DocTransaction)
    tx.closed = true
    empty!(tx.drafts)
    return nothing
end

"""
Atomically write one document, optionally checking its expected version.
"""
function write_document!(s::Session, d::DocumentDef, value; expected_version=nothing)
    tx = transaction(s)
    if expected_version !== nothing
        current = read_document(s, d).version
        current == expected_version ||
            throw(DurableError("document $(document_key(d)) version mismatch: expected $expected_version, store $current"))
    end
    write(tx, d, value)
    commit!(tx)
    return read_document(s, d)
end
