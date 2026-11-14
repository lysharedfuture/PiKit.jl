const LOG_TAG = "durable_storage"

"""Base interface for durable stores."""
abstract type Storage end

"""Raised when a store is already locked by a live writer."""
struct StoreLockedError <: Exception
    path::String
end
Base.showerror(io::IO, e::StoreLockedError) = print(io, "durable store is locked: ", e.path)

"""Raised when a complete JSONL line is malformed."""
struct StoreCorruptError <: Exception
    path::String
    line::Int
    message::String
end
function Base.showerror(io::IO, e::StoreCorruptError)
    print(io, "corrupt durable store ", e.path, " line ", e.line, ": ", e.message)
end

"""
In-memory [`Storage`](@ref) used by tests and ephemeral harnesses.
"""
mutable struct MemoryStorage <: Storage
    commits::Vector{Dict{String,Any}}
    closed::Bool
end
MemoryStorage() = MemoryStorage(Dict{String,Any}[], false)

"""
JSONL format-1 [`Storage`](@ref) rooted at a directory.
"""
mutable struct JsonlStorage <: Storage
    path::String
    fsync::Bool
    read_only::Bool
    lock_path::String
    locked::Bool
    commits::Vector{Dict{String,Any}}
    sidecars::Dict{String,Vector{Dict{String,Any}}}
    closed::Bool
end

function _crash_point(name::AbstractString)
    target = get(ENV, "PIKIT_DURABLE_CRASH_POINT", "")
    target == name && Base.exit(137)
    return nothing
end

"""Invoke the crash hook named `name` when `PIKIT_DURABLE_CRASH_POINT` matches."""
crash_point!(name::AbstractString) = _crash_point(name)

function _read_complete_lines(path::String; truncate::Bool)
    isfile(path) || return String[], false
    bytes = read(path)
    last_newline = findlast(==(UInt8('\n')), bytes)
    torn = last_newline === nothing ? !isempty(bytes) : last_newline != length(bytes)
    if last_newline !== nothing
        bytes = bytes[1:last_newline]
    elseif isempty(bytes)
        return String[], false
    else
        bytes = UInt8[]
    end
    if torn && truncate
        open(path, "w") do io
            write(io, bytes)
        end
        @warn "truncated torn final JSONL line" _group=LOG_TAG path=path
    end
    text = String(copy(bytes))
    isempty(text) && return String[], torn
    return split(text, '\n'; keepempty=false), torn
end

function _validate_commit(line::AbstractString, path::String, lineno::Int)
    parsed = try
        json_parse(line)
    catch err
        throw(StoreCorruptError(path, lineno, "invalid JSON: $(sprint(showerror, err))"))
    end
    parsed isa AbstractDict || throw(StoreCorruptError(path, lineno, "commit is not an object"))
    get(parsed, "format", nothing) == 1 || throw(StoreCorruptError(path, lineno, "unsupported format"))
    get(parsed, "type", nothing) == "commit" || throw(StoreCorruptError(path, lineno, "not a commit line"))
    get(parsed, "seq", nothing) isa Integer || throw(StoreCorruptError(path, lineno, "missing seq"))
    get(parsed, "writes", nothing) isa AbstractVector || throw(StoreCorruptError(path, lineno, "missing writes"))
    return Dict{String,Any}(String(k) => v for (k, v) in parsed)
end

function _load_jsonl(path::String; read_only::Bool)
    main = joinpath(path, "main.jsonl")
    lines, _ = _read_complete_lines(main; truncate=!read_only)
    commits = Dict{String,Any}[]
    for (i, line) in enumerate(lines)
        push!(commits, _validate_commit(line, main, i))
    end
    sidecars = Dict{String,Vector{Dict{String,Any}}}()
    if isdir(path)
        for name in readdir(path)
            (startswith(name, "task-") || startswith(name, "doc-")) || continue
            endswith(name, ".jsonl") || continue
            f = joinpath(path, name)
            slines, _ = _read_complete_lines(f; truncate=!read_only)
            records = Dict{String,Any}[]
            for (i, line) in enumerate(slines)
                parsed = try
                    json_parse(line)
                catch err
                    throw(StoreCorruptError(f, i, "invalid JSON: $(sprint(showerror, err))"))
                end
                (parsed isa AbstractDict && get(parsed, "format", nothing) == 1 &&
                 get(parsed, "type", nothing) == "record") ||
                    throw(StoreCorruptError(f, i, "not a record line"))
                push!(records, Dict{String,Any}(String(k) => v for (k, v) in parsed))
            end
            sidecars[name] = records
        end
    end
    return commits, sidecars
end

function _lock_store!(path::String; force::Bool=false)
    lock = joinpath(path, ".lock")
    if isdir(lock)
        pidfile = joinpath(lock, "pid")
        pid = isfile(pidfile) ? tryparse(Int, strip(read(pidfile, String))) : nothing
        alive = false
        if pid !== nothing && Sys.isunix()
            alive = ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(0)) == 0
        end
        if alive && !force
            throw(StoreLockedError(path))
        end
        rm(lock; recursive=true, force=true)
        @warn "removed stale durable store lock" _group=LOG_TAG path=path pid=pid
    end
    mkdir(lock)
    write(joinpath(lock, "pid"), string(getpid()))
    return lock
end

function _unlock_store!(s::JsonlStorage)
    s.locked || return nothing
    rm(s.lock_path; recursive=true, force=true)
    s.locked = false
    return nothing
end

"""
    open_store(path; fsync=false, read_only=false, force_unlock=false)

Open a JSONL format-1 store. `path === nothing` returns an in-memory store.
"""
function open_store(path; fsync::Bool=false, read_only::Bool=false, force_unlock::Bool=false)
    path === nothing && return MemoryStorage()
    p = abspath(String(path))
    if isfile(p)
        throw(ArgumentError("durable store path is a file, not a directory: $p"))
    end
    if !read_only
        mkpath(p)
    elseif !isdir(p)
        throw(ArgumentError("durable store does not exist: $p"))
    end
    commits, sidecars = _load_jsonl(p; read_only=read_only)
    lock_path = ""
    locked = false
    if !read_only
        lock_path = _lock_store!(p; force=force_unlock)
        locked = true
    end
    return JsonlStorage(p, fsync, read_only, lock_path, locked, commits, sidecars, false)
end

function _write_record_sidecar(s::JsonlStorage, kind::String, payload)
    isempty(kind) && return nothing
    id = get(payload, "id", nothing)
    if kind == "document"
        key = String(get(payload, "key", ""))
        isempty(key) && return nothing
        id = string(hash(key))
    end
    id === nothing && return nothing
    filename = kind == "task" ? "task-$(id).jsonl" : kind == "document" ? "doc-$(id).jsonl" : ""
    isempty(filename) && return nothing
    file = joinpath(s.path, filename)
    existing = get(s.sidecars, filename, Dict{String,Any}[])
    ordinal = length(existing) + 1
    line = json_write(Dict{String,Any}("format" => 1, "type" => "record",
                                        "seq" => get(payload, "seq", 0), "ordinal" => ordinal,
                                        "payload" => payload))
    open(file, "a") do io
        write(io, line, "\n")
        flush(io)
    end
    push!(existing, Dict{String,Any}("format" => 1, "type" => "record",
                                      "seq" => get(payload, "seq", 0), "ordinal" => ordinal,
                                      "payload" => payload))
    s.sidecars[filename] = existing
    return nothing
end

"""Append one commit. Writes are published only after the main marker is durable."""
function commit!(s::MemoryStorage, seq::Int, writes::Vector{Dict{String,Any}}; deferred::Bool=false)
    s.closed && throw(ArgumentError("durable store is closed"))
    push!(s.commits, Dict{String,Any}("format" => 1, "type" => "commit", "seq" => seq,
                                      "writes" => writes))
    return nothing
end

function commit!(s::JsonlStorage, seq::Int, writes::Vector{Dict{String,Any}}; deferred::Bool=false)
    s.closed && throw(ArgumentError("durable store is closed"))
    s.read_only && throw(ArgumentError("durable store is read-only: $(s.path)"))
    if !deferred
        _crash_point("after_sidecar")
        for w in writes
            kind = String(get(w, "kind", ""))
            payload = get(w, "payload", nothing)
            payload isa AbstractDict || continue
            _write_record_sidecar(s, kind, payload)
        end
        s.fsync && _fsync_dir(s.path)
        _crash_point("before_marker")
    end
    marker = Dict{String,Any}("format" => 1, "type" => "commit", "seq" => seq, "writes" => writes)
    open(joinpath(s.path, "main.jsonl"), "a") do io
        write(io, json_write(marker), "\n")
        flush(io)
        s.fsync && _fsync_io(io)
    end
    push!(s.commits, marker)
    return nothing
end

function _fsync_io(io)
    try
        flush(io)
        ccall(:fsync, Cint, (Cint,), Base.fd(io))
    catch err
        @debug "fsync failed" _group=LOG_TAG exception=(err, catch_backtrace())
    end
    return nothing
end

function _fsync_dir(path)
    Sys.isunix() || return nothing
    try
        fd = ccall(:open, Cint, (Cstring, Cint), path, 0)
        fd >= 0 && (ccall(:fsync, Cint, (Cint,), fd); ccall(:close, Cint, (Cint,), fd))
    catch err
        @debug "directory fsync failed" _group=LOG_TAG path=path exception=(err, catch_backtrace())
    end
    return nothing
end

"""
Close a store and release its single-writer lock.
"""
function close_store!(s::JsonlStorage)
    _unlock_store!(s)
    s.closed = true
    return nothing
end
close_store!(s::MemoryStorage) = (s.closed = true; nothing)
