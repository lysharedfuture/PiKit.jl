const LOG_TAG = "ai_credentials"

function _auth_paths(agent_dir)
    return unique([joinpath(homedir(), ".pikit", "auth.json"),
                   joinpath(dirname(agent_dir), "auth.json"),
                   joinpath(agent_dir, "auth.json")])
end

function _read_auth_file(path)
    isfile(path) || return nothing
    if !Sys.iswindows()
        mode = stat(path).mode & 0o777
        mode != 0o600 && @warn "auth.json permissions are not 0600" _group=LOG_TAG path=path mode=string(mode, base=8)
    end
    try
        return json_parse(read(path, String))
    catch err
        @warn "unable to parse auth.json" _group=LOG_TAG path=path exception=(err, catch_backtrace())
        return nothing
    end
end

function _value_from_auth(data, provider)
    data === nothing && return nothing
    v = get(data, provider, nothing)
    v === nothing && (v = get(data, "apiKeys", nothing))
    v isa AbstractDict && provider in keys(v) && (v = v[provider])
    v isa AbstractDict && (v = get(v, "key", get(v, "apiKey", get(v, "token", nothing))))
    v isa AbstractString && return String(v)
    return nothing
end

function _expand_key(value)
    value isa AbstractString || return nothing
    s = String(value)
    startswith(s, '!') && begin
        @warn "command substitution in apiKey is not supported" _group=LOG_TAG
        return nothing
    end
    m = match(r"^\$\{([A-Za-z_][A-Za-z0-9_]*)\}$", s)
    m !== nothing && return get(ENV, m.captures[1], nothing)
    m = match(r"^\$([A-Za-z_][A-Za-z0-9_]*)$", s)
    m !== nothing && return get(ENV, m.captures[1], nothing)
    return s
end

function _catalog_api_key(provider)
    path = joinpath(@__DIR__, "models.json")
    isfile(path) || return nothing
    raw = json_parse(read(path, String))
    providers = get(raw, "providers", Dict{String,Any}())
    conf = get(providers, provider, nothing)
    conf === nothing && return nothing
    return _expand_key(get(conf, "apiKey", nothing))
end

"""
    resolve_credential(provider; cli_override=nothing, agent_dir=...) -> (type, value)

Resolve `(auth_type, secret)` for `provider`, where `auth_type` is
`"api_key"` or `"oauth"`. OAuth entries are refreshed when expired.
"""
function resolve_credential(provider::AbstractString; cli_override=nothing,
                            agent_dir=joinpath(homedir(), ".pikit", "agent"))
    if cli_override !== nothing && !isempty(cli_override)
        return ("api_key", String(cli_override))
    end
    for path in _auth_paths(agent_dir)
        data = _read_auth_file(path)
        data === nothing && continue
        entry = get(data, String(provider), nothing)
        if entry isa AbstractDict && get(entry, "type", "") == "oauth"
            token = oauth_access_token(provider; agent_dir=agent_dir)
            return ("oauth", token)
        end
        key = _value_from_auth(data, provider)
        key !== nothing && !isempty(key) && return ("api_key", key)
    end
    key = _catalog_api_key(provider)
    key !== nothing && !isempty(key) && return ("api_key", key)
    env_key = get(ENV, provider_api_key_hint(provider), nothing)
    return env_key === nothing ? (nothing, nothing) : ("api_key", env_key)
end

function credential_type(provider::AbstractString; agent_dir=joinpath(homedir(), ".pikit", "agent"))
    for path in _auth_paths(agent_dir)
        data = _read_auth_file(path)
        data === nothing && continue
        entry = get(data, String(provider), nothing)
        entry isa AbstractDict && haskey(entry, "type") && return String(entry["type"])
    end
    return nothing
end

"""
    resolve_api_key(provider; cli_override=nothing, agent_dir=joinpath(homedir(), ".pikit", "agent")) -> Union{String,Nothing}

Resolve the secret for `provider`. Returns an OAuth access token (refreshed when
expired) or an API key, or `nothing` when none is configured.
"""
function resolve_api_key(provider::AbstractString; cli_override=nothing, agent_dir=joinpath(homedir(), ".pikit", "agent"))
    typ, value = resolve_credential(provider; cli_override=cli_override, agent_dir=agent_dir)
    return value
end
