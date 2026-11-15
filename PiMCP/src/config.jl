const LOG_TAG = "mcp_config"

const SERVER_NAME_RE = r"^[A-Za-z0-9_-]+$"
const LOOPBACK_HOSTS = ("localhost", "127.0.0.1", "[::1]")

struct ValidatedServerConfig
    kind::Symbol
    name::String
    config::Dict{String,Any}
    error::Union{Nothing,String}
end

is_valid(c::ValidatedServerConfig) = c.kind != :invalid

function _string_map(value)
    value isa AbstractDict || return nothing
    all(v -> v isa AbstractString, values(value)) || return nothing
    return Dict{String,String}(String(k) => String(v) for (k, v) in value)
end

function _valid_http_url(value)
    value isa AbstractString || return false
    return occursin(r"^https?://[^\s]+$"i, value)
end

function _loopback_redirect(value)
    value isa AbstractString || return false
    m = match(r"^http://(localhost|127\.0\.0\.1|\[::1\])(?::(\d+))?(/[^\?#]*)?$"i, value)
    return m !== nothing
end

function _validate_oauth(value, options::AbstractDict)
    value === nothing && return nothing
    is_object(value) || return "oauth must be an object"
    client_id = get(value, "clientId", nothing)
    client_id === nothing || client_id isa AbstractString || return "oauth.clientId must be a string"
    secret = get(value, "clientSecret", nothing)
    secret === nothing || secret isa AbstractString || return "oauth.clientSecret must be a string"
    port = get(value, "callbackPort", nothing)
    if port !== nothing
        (port isa Integer && 1 <= port <= 65535) || return "oauth.callbackPort must be a port number"
    end
    callback_url = get(value, "callbackUrl", nothing)
    if callback_url !== nothing
        _loopback_redirect(callback_url) ||
            return "oauth.callbackUrl must be an http URI on localhost, 127.0.0.1, or [::1] without query or fragment"
        m = match(r":(\d+)", callback_url)
        if m !== nothing && port !== nothing && parse(Int, m.captures[1]) != port
            return "oauth.callbackUrl and oauth.callbackPort name different ports"
        end
    end
    scope = get(value, "scope", nothing)
    scope === nothing || scope isa AbstractString || return "oauth.scope must be a string"
    client_name = get(value, "clientName", nothing)
    (client_name === nothing || (client_name isa AbstractString && !isempty(strip(client_name)))) ||
        return "oauth.clientName must be a non-empty string"
    registration = get(value, "clientRegistration", nothing)
    if registration !== nothing && registration ∉ ("auto", "dcr", "cimd")
        return "oauth.clientRegistration must be \"auto\", \"dcr\", or \"cimd\""
    end
    if registration == "cimd"
        (client_id === nothing && client_name === nothing) ||
            return "oauth.clientRegistration \"cimd\" cannot be combined with oauth.clientId or oauth.clientName"
        checker = get(options, :check_metadata_document_callback, nothing)
        checker === nothing &&
            return "oauth.clientRegistration \"cimd\" is not supported: there are no Client ID Metadata Documents"
        err = checker(callback_url)
        err === nothing || return String(err)
    end
    metadata_url = get(value, "authServerMetadataUrl", nothing)
    if metadata_url !== nothing
        (_valid_http_url(metadata_url) &&
         (startswith(metadata_url, "https://") ||
          any(h -> occursin(h, metadata_url), LOOPBACK_HOSTS))) ||
            return "oauth.authServerMetadataUrl must be an https URL, or http on localhost, 127.0.0.1, or [::1]"
    end
    return nothing
end

"""
    validate_server_config(name, entry; options=Dict()) -> ValidatedServerConfig

Validate one `mcpServers` entry. Recognizes stdio (`command`, `args`, `env`,
`cwd`) and Streamable HTTP (`url`, `headers`, `oauth`), plus `enabled`,
`description`, and `timeout`. Unknown fields are kept in `config` for the
application; `\${VAR}` and relative paths are not resolved here.

`options` may hold `:check_metadata_document_callback(callback_url)`, required
for `oauth.clientRegistration="cimd"`.
"""
function validate_server_config(name::AbstractString, entry; options=Dict{Symbol,Any}())
    config = is_object(entry) ? Dict{String,Any}(String(k) => v for (k, v) in entry) :
                                Dict{String,Any}()
    invalid(msg) = ValidatedServerConfig(:invalid, String(name), config, msg)
    occursin(SERVER_NAME_RE, String(name)) ||
        return invalid("invalid server name \"$(name)\" (use letters, digits, \"_\" and \"-\")")
    is_object(entry) || return invalid("server \"$(name)\" must be an object")
    enabled = get(config, "enabled", nothing)
    enabled === nothing || enabled isa Bool || return invalid("server \"$(name)\": enabled must be a boolean")
    description = get(config, "description", nothing)
    description === nothing || description isa AbstractString ||
        return invalid("server \"$(name)\": description must be a string")
    timeout = get(config, "timeout", nothing)
    (timeout === nothing || (timeout isa Real && timeout > 0)) ||
        return invalid("server \"$(name)\": timeout must be a positive number of seconds")

    typ = get(config, "type", nothing)
    typ == "sse" && return invalid("server \"$(name)\": legacy SSE transport is not supported; use the streamable HTTP URL")
    if typ !== nothing && typ ∉ ("stdio", "http", "streamable-http")
        return invalid("server \"$(name)\": type must be \"stdio\" or \"http\"")
    end

    url = get(config, "url", nothing)
    command = get(config, "command", nothing)
    if url isa AbstractString && (typ === nothing || typ in ("http", "streamable-http"))
        _valid_http_url(url) || return invalid("server \"$(name)\": url must be an http or https URL")
        headers = get(config, "headers", nothing)
        if headers !== nothing
            _string_map(headers) === nothing &&
                return invalid("server \"$(name)\": headers must map names to strings")
        end
        oauth_error = _validate_oauth(get(config, "oauth", nothing), options)
        oauth_error === nothing || return invalid("server \"$(name)\": $(oauth_error)")
        return ValidatedServerConfig(:http, String(name), config, nothing)
    end
    if command isa AbstractString && (typ === nothing || typ == "stdio")
        args = get(config, "args", nothing)
        if args !== nothing
            (args isa AbstractVector && all(a -> a isa AbstractString, args)) ||
                return invalid("server \"$(name)\": args must be an array of strings")
        end
        env = get(config, "env", nothing)
        env === nothing || _string_map(env) !== nothing ||
            return invalid("server \"$(name)\": env must map names to strings")
        cwd = get(config, "cwd", nothing)
        cwd === nothing || cwd isa AbstractString ||
            return invalid("server \"$(name)\": cwd must be a string")
        return ValidatedServerConfig(:stdio, String(name), config, nothing)
    end
    return invalid("server \"$(name)\" needs either \"command\" (stdio) or \"url\" (streamable HTTP)")
end

"""Whether an entry only overrides fields of a server defined elsewhere."""
is_server_override(entry) = is_object(entry) &&
    !haskey(entry, "command") && !haskey(entry, "url") && !haskey(entry, "type")
