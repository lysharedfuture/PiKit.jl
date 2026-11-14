const LOG_TAG = "ai_auth_store"

import FileWatching

const AUTH_FILE_MODE = 0o600
const AUTH_DIR_MODE = 0o700

"""Directory holding credentials: `PIKIT_AGENT_DIR` or `~/.pikit/agent`."""
function auth_agent_dir()
    dir = get(ENV, "PIKIT_AGENT_DIR", "")
    return isempty(dir) ? joinpath(homedir(), ".pikit", "agent") : String(dir)
end

"""Canonical write path: `\$PIKIT_AGENT_DIR/auth.json`."""
auth_store_path(; agent_dir=auth_agent_dir()) = joinpath(agent_dir, "auth.json")

"""Read candidates in the v0.1 compatibility order."""
auth_read_paths(; agent_dir=auth_agent_dir()) = _auth_paths(agent_dir)

function _chmod_file(path, mode)
    Sys.iswindows() && return nothing
    try
        chmod(path, mode)
    catch err
        @warn "unable to set auth file permissions" _group=LOG_TAG path=path exception=(err, catch_backtrace())
    end
    return nothing
end

function _ensure_auth_dir(dir)
    isdir(dir) || mkpath(dir)
    Sys.iswindows() || chmod(dir, AUTH_DIR_MODE)
    return dir
end

function _valid_auth_entry(entry)
    entry isa AbstractDict || return false
    typ = get(entry, "type", nothing)
    typ isa AbstractString || return false
    typ == "oauth" && return get(entry, "access", nothing) isa AbstractString
    typ == "api_key" && return get(entry, "key", nothing) isa AbstractString
    return false
end

function _read_auth_store_at(path)
    isfile(path) || return nothing
    try
        data = json_parse(read(path, String))
        return data isa AbstractDict ? data : nothing
    catch err
        @warn "unable to parse auth.json" _group=LOG_TAG path=path exception=(err, catch_backtrace())
        return nothing
    end
end

"""
    auth_entries(; agent_dir) -> Dict{String,Any}

Read credentials from the first parsable file in the v0.1 compatibility order.
"""
function auth_entries(; agent_dir=auth_agent_dir())
    for path in auth_read_paths(; agent_dir=agent_dir)
        data = _read_auth_store_at(path)
        data === nothing || return Dict{String,Any}(String(k) => v for (k, v) in data)
    end
    return Dict{String,Any}()
end

"""Return the stored credential for `provider`, or `nothing`."""
function auth_get(provider::AbstractString; agent_dir=auth_agent_dir())
    entries = auth_entries(; agent_dir=agent_dir)
    entry = get(entries, String(provider), nothing)
    return entry isa AbstractDict ? entry : nothing
end

"""
    auth_write!(entry; agent_dir)

Atomically merge one provider entry into the canonical auth file while holding a
per-provider cross-process lock. The file is created with mode 0600.
"""
function _with_auth_lock(f, provider::String, dir::String)
    lockpath = joinpath(dir, ".auth.$(provider).lock")
    return FileWatching.Pidfile.mkpidlock(f, lockpath; stale_age=15)
end

# Caller must hold the provider lock.
function _auth_write_locked!(provider::String, entry, path::String)
    current = _read_auth_store_at(path)
    data = current === nothing ? Dict{String,Any}() : Dict{String,Any}(current)
    data[provider] = Dict{String,Any}(String(k) => v for (k, v) in entry)
    tmp = path * ".tmp.$(getpid())"
    open(tmp, "w") do io
        write(io, json_write(data))
    end
    _chmod_file(tmp, AUTH_FILE_MODE)
    mv(tmp, path; force=true)
    _chmod_file(path, AUTH_FILE_MODE)
    return nothing
end

function auth_write!(provider::AbstractString, entry; agent_dir=auth_agent_dir())
    provider = String(provider)
    _valid_auth_entry(entry) ||
        throw(ArgumentError("invalid auth entry for $provider: expected type=oauth with access or type=api_key with key"))
    dir = _ensure_auth_dir(agent_dir)
    path = auth_store_path(; agent_dir=dir)
    _with_auth_lock(provider, dir) do
        _auth_write_locked!(provider, entry, path)
    end
    @info "auth credential stored" _group=LOG_TAG provider=provider path=path
    return nothing
end

"""Remove `provider` from the canonical auth file. Returns whether it existed."""
function auth_delete!(provider::AbstractString; agent_dir=auth_agent_dir())
    provider = String(provider)
    dir = _ensure_auth_dir(agent_dir)
    path = auth_store_path(; agent_dir=dir)
    lockpath = joinpath(dir, ".auth.$(provider).lock")
    removed = false
    FileWatching.Pidfile.mkpidlock(lockpath; stale_age=15) do
        current = _read_auth_store_at(path)
        current === nothing && return nothing
        data = Dict{String,Any}(current)
        removed = haskey(data, provider)
        delete!(data, provider)
        if isempty(data)
            isfile(path) && rm(path; force=true)
        else
            tmp = path * ".tmp.$(getpid())"
            open(tmp, "w") do io
                write(io, json_write(data))
            end
            _chmod_file(tmp, AUTH_FILE_MODE)
            mv(tmp, path; force=true)
        end
    end
    removed && @info "auth credential removed" _group=LOG_TAG provider=provider
    return removed
end

"""Non-secret status of all stored credentials, keyed by provider."""
function auth_status(; agent_dir=auth_agent_dir(), now_ms=time_millis())
    out = Dict{String,Any}()
    for (provider, entry) in auth_entries(; agent_dir=agent_dir)
        entry isa AbstractDict || continue
        typ = String(get(entry, "type", "unknown"))
        info = Dict{String,Any}("type" => typ)
        if typ == "oauth"
            expires = get(entry, "expires", nothing)
            info["hasRefresh"] = get(entry, "refresh", nothing) isa AbstractString
            info["expires"] = expires
            info["expired"] = expires isa Number ? now_ms >= Int(expires) : nothing
        elseif typ == "api_key"
            info["hasKey"] = get(entry, "key", nothing) isa AbstractString
        end
        out[String(provider)] = info
    end
    return out
end
