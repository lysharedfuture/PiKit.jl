const LOG_TAG = "mcp_oauth"

abstract type TokenStorage end

mutable struct OAuthTokens
    access_token::String
    refresh_token::Union{Nothing,String}
    expires_at::Union{Nothing,DateTime}
    token_type::String
    scope::Union{Nothing,String}
end
OAuthTokens(access::AbstractString; refresh_token=nothing, expires_at=nothing,
            token_type::AbstractString="Bearer", scope=nothing) =
    OAuthTokens(String(access), refresh_token === nothing ? nothing : String(refresh_token),
                expires_at, String(token_type), scope === nothing ? nothing : String(scope))

function token_expired(tokens::OAuthTokens; skew_seconds::Int=30)
    tokens.expires_at === nothing && return false
    return now(UTC) + Second(skew_seconds) >= tokens.expires_at
end

mutable struct MemoryTokenStorage <: TokenStorage
    tokens::Union{Nothing,OAuthTokens}
    lock::ReentrantLock
end
MemoryTokenStorage(tokens=nothing) = MemoryTokenStorage(tokens, ReentrantLock())

mutable struct StaticTokenStorage <: TokenStorage
    tokens::OAuthTokens
end

get_tokens(storage::MemoryTokenStorage) = lock(storage.lock) do
    storage.tokens
end
get_tokens(storage::StaticTokenStorage) = storage.tokens

set_tokens!(storage::MemoryTokenStorage, tokens) = lock(storage.lock) do
    storage.tokens = tokens
    return tokens
end
set_tokens!(::StaticTokenStorage, tokens) = tokens

clear_tokens!(storage::MemoryTokenStorage) = lock(storage.lock) do
    storage.tokens = nothing
end
clear_tokens!(::StaticTokenStorage) = nothing

abstract type AuthProvider end

struct StaticAuthProvider <: AuthProvider
    headers::Dict{String,String}
end
StaticAuthProvider(headers::AbstractDict=Dict{String,String}()) =
    StaticAuthProvider(Dict{String,String}(String(k) => String(v) for (k, v) in headers))

struct DynamicAuthProvider <: AuthProvider
    provider::Function
end

current_headers(p::StaticAuthProvider) = copy(p.headers)
refresh_auth!(::Any) = false
auth_required_error(::Any) = OAuthRequiredError("OAuth authorization required")
current_headers(p::DynamicAuthProvider) = Dict{String,String}(String(k) => String(v) for (k, v) in p.provider())
refresh_auth!(::StaticAuthProvider) = false
refresh_auth!(::DynamicAuthProvider) = false

struct OAuthRequiredError <: Exception
    message::String
    authorization_url::Union{Nothing,String}
end
OAuthRequiredError(message::AbstractString; authorization_url=nothing) =
    OAuthRequiredError(String(message), authorization_url === nothing ? nothing : String(authorization_url))

Base.showerror(io::IO, err::OAuthRequiredError) = print(io, err.message)

mutable struct OAuthClientProvider <: AuthProvider
    server_url::String
    metadata_url::Union{Nothing,String}
    client_id::Union{Nothing,String}
    client_secret::Union{Nothing,String}
    redirect_uri::String
    scope::Union{Nothing,String}
    storage::TokenStorage
    metadata::Union{Nothing,Dict{String,Any}}
    code_verifier::Union{Nothing,String}
    state::Union{Nothing,String}
    lock::ReentrantLock
end

function OAuthClientProvider(; server_url::AbstractString, metadata_url=nothing,
                             client_id=nothing, client_secret=nothing,
                             redirect_uri::AbstractString="http://127.0.0.1:0/callback",
                             scope=nothing, storage::TokenStorage=MemoryTokenStorage())
    return OAuthClientProvider(String(server_url),
                               metadata_url === nothing ? nothing : String(metadata_url),
                               client_id === nothing ? nothing : String(client_id),
                               client_secret === nothing ? nothing : String(client_secret),
                               String(redirect_uri), scope === nothing ? nothing : String(scope),
                               storage, nothing, nothing, nothing, ReentrantLock())
end

function _url_encode(value)
    return HTTP.escapeuri(String(value))
end

function _origin(url::AbstractString)
    m = match(r"^(https?://[^/]+)", String(url))
    return m === nothing ? String(url) : m.captures[1]
end

function _http_json(method::AbstractString, url::AbstractString; headers=Dict{String,String}(),
                    body=nothing, query=nothing, timeout=30)
    query === nothing || (url = url * (occursin("?", url) ? "&" : "?") * query)
    header_dict = Dict{String,String}("Accept" => "application/json")
    for (k, v) in headers
        header_dict[String(k)] = String(v)
    end
    opts = Dict{Symbol,Any}(:headers => header_dict,
                            :readtimeout => Int(timeout),
                            :connect_timeout => Int(timeout))
    body === nothing || (opts[:body] = body)
    response = HTTP.request(String(method), String(url); opts...)
    status = Int(response.status)
    text = String(response.body)
    data = isempty(strip(text)) ? Dict{String,Any}() : JSON.parse(text)
    if status < 200 || status >= 300
        message = data isa AbstractDict ? get(data, "error_description", get(data, "error", text)) : text
        throw(McpError(status, "OAuth request failed: $(message)", data))
    end
    data isa AbstractDict || throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid OAuth JSON response"))
    return Dict{String,Any}(String(k) => v for (k, v) in data)
end

"""
    discover_authorization_server(server_url; metadata_url=nothing, timeout=30)

Discover OAuth metadata via RFC 9728 protected-resource metadata and RFC 8414
authorization-server metadata (OpenID discovery as fallback). Loopback HTTP is
accepted for tests.
"""
function discover_authorization_server(server_url::AbstractString; metadata_url=nothing, timeout=30)
    if metadata_url !== nothing
        return _http_json("GET", metadata_url; timeout=timeout)
    end
    origin = _origin(server_url)
    protected = nothing
    for path in ("/.well-known/oauth-protected-resource",)
        try
            protected = _http_json("GET", origin * path; timeout=timeout)
            break
        catch err
            @debug "OAuth protected resource metadata unavailable" _group=LOG_TAG endpoint=origin * path exception=(err, catch_backtrace())
        end
    end
    auth_servers = protected === nothing ? nothing : get(protected, "authorization_servers", nothing)
    auth_origin = (auth_servers isa AbstractVector && !isempty(auth_servers) &&
                   auth_servers[1] isa AbstractString) ? String(auth_servers[1]) : origin
    last_error = nothing
    for path in ("/.well-known/oauth-authorization-server", "/.well-known/openid-configuration")
        try
            metadata = _http_json("GET", auth_origin * path; timeout=timeout)
            get(metadata, "authorization_endpoint", nothing) isa AbstractString ||
                throw(McpError(JSON_RPC_INVALID_REQUEST, "OAuth metadata has no authorization_endpoint"))
            get(metadata, "token_endpoint", nothing) isa AbstractString ||
                throw(McpError(JSON_RPC_INVALID_REQUEST, "OAuth metadata has no token_endpoint"))
            return metadata
        catch err
            last_error = err
        end
    end
    throw(last_error === nothing ? ErrorException("OAuth discovery failed") : last_error)
end

function _ensure_metadata!(p::OAuthClientProvider)
    p.metadata === nothing || return p.metadata
    p.metadata = discover_authorization_server(p.server_url; metadata_url=p.metadata_url)
    return p.metadata
end

"""Base64url without padding."""
function _base64url(data::AbstractVector{UInt8})
    return replace(replace(base64encode(data), '+' => '-', '/' => '_'), '=' => "")
end

function _pkce_pair()
    verifier = _base64url(rand(UInt8, 32))
    challenge = _base64url(sha256(verifier))
    return (verifier=verifier, challenge=challenge)
end

function _random_state()
    return _base64url(rand(UInt8, 16))
end

"""
    register_client(metadata, redirect_uri; client_name="pikit", scope=nothing, timeout=30)

Dynamic Client Registration (RFC 7591). Returns a client id.
"""
function register_client(metadata::AbstractDict, redirect_uri::AbstractString;
                         client_name::AbstractString="pikit", scope=nothing, timeout=30)
    endpoint = get(metadata, "registration_endpoint", nothing)
    endpoint isa AbstractString || throw(McpError(JSON_RPC_INVALID_REQUEST,
                                                  "Authorization server has no registration_endpoint"))
    body = Dict{String,Any}(
        "client_name" => String(client_name),
        "redirect_uris" => [String(redirect_uri)],
        "grant_types" => ["authorization_code", "refresh_token"],
        "response_types" => ["code"],
        "token_endpoint_auth_method" => "none",
    )
    scope === nothing || (body["scope"] = String(scope))
    data = _http_json("POST", endpoint; headers=Dict("Content-Type" => "application/json"),
                      body=JSON.json(body), timeout=timeout)
    client_id = get(data, "client_id", nothing)
    client_id isa AbstractString ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Client registration returned no client_id"))
    return client_id
end

"""
    authorization_url(provider; state=nothing, code_verifier=nothing, scope=nothing)

Build the authorization URL and return `(url, state, code_verifier)`. Registers
a client when the provider has no `client_id`.
"""
function authorization_url(p::OAuthClientProvider; state=nothing, code_verifier=nothing,
                           scope=nothing, client_name::AbstractString="pikit")
    metadata = _ensure_metadata!(p)
    if p.client_id === nothing
        p.client_id = register_client(metadata, p.redirect_uri;
                                      client_name=client_name,
                                      scope=scope === nothing ? p.scope : scope)
    end
    pkce = code_verifier === nothing ? _pkce_pair() :
           (verifier=String(code_verifier), challenge=_base64url(sha256(String(code_verifier))))
    state === nothing && (state = _random_state())
    p.code_verifier = pkce.verifier
    p.state = String(state)
    params = [
        "response_type" => "code",
        "client_id" => p.client_id,
        "redirect_uri" => p.redirect_uri,
        "code_challenge" => pkce.challenge,
        "code_challenge_method" => "S256",
        "state" => String(state),
    ]
    effective_scope = scope !== nothing ? scope :
        p.scope !== nothing ? p.scope :
        get(metadata, "scopes_supported", nothing) isa AbstractVector ?
            join(get(metadata, "scopes_supported", String[]), " ") : nothing
    effective_scope === nothing || push!(params, "scope" => String(effective_scope))
    resource = get(metadata, "resource", nothing)
    resource isa AbstractString && push!(params, "resource" => resource)
    endpoint = String(metadata["authorization_endpoint"])
    query = join(["$(_url_encode(k))=$(_url_encode(v))" for (k, v) in params], "&")
    return (url=endpoint * (occursin("?", endpoint) ? "&" : "?") * query,
            state=String(state), code_verifier=pkce.verifier)
end

function _parse_token_response(data::AbstractDict)
    access = get(data, "access_token", nothing)
    access isa AbstractString || throw(McpError(JSON_RPC_INVALID_REQUEST, "OAuth response has no access_token"))
    expires_in = get(data, "expires_in", nothing)
    expires_at = expires_in isa Number ? now(UTC) + Second(Int(expires_in)) : nothing
    return OAuthTokens(String(access);
        refresh_token=get(data, "refresh_token", nothing),
        expires_at=expires_at,
        token_type=something(get(data, "token_type", nothing), "Bearer"),
        scope=get(data, "scope", nothing))
end

function _token_request(p::OAuthClientProvider, form::Dict{String,String})
    metadata = _ensure_metadata!(p)
    endpoint = String(metadata["token_endpoint"])
    body = join(["$(_url_encode(k))=$(_url_encode(v))" for (k, v) in form], "&")
    headers = Dict("Content-Type" => "application/x-www-form-urlencoded")
    data = _http_json("POST", endpoint; headers=headers, body=body)
    tokens = _parse_token_response(data)
    set_tokens!(p.storage, tokens)
    tokens
end

"""
    complete_authorization!(provider, code; state=nothing, expected_state=provider.state)

Exchange an authorization code. Rejects a state mismatch before any token
request. Returns [`OAuthTokens`](@ref).
"""
function complete_authorization!(p::OAuthClientProvider, code::AbstractString;
                                 state=nothing, expected_state=p.state)
    expected_state === nothing || state == expected_state ||
        throw(OAuthRequiredError("OAuth state mismatch; authorization rejected"))
    p.code_verifier === nothing &&
        throw(OAuthRequiredError("No PKCE code verifier; start authorization_url first"))
    p.client_id === nothing && throw(OAuthRequiredError("OAuth client_id is not registered"))
    form = Dict{String,String}(
        "grant_type" => "authorization_code",
        "code" => String(code),
        "redirect_uri" => p.redirect_uri,
        "client_id" => p.client_id,
        "code_verifier" => p.code_verifier,
    )
    p.client_secret === nothing || (form["client_secret"] = p.client_secret)
    return _token_request(p, form)
end

"""Refresh the stored token. Returns the new tokens, or `nothing` without a refresh token."""
function refresh_tokens!(p::OAuthClientProvider)
    tokens = get_tokens(p.storage)
    tokens === nothing && return nothing
    tokens.refresh_token === nothing && return nothing
    p.client_id === nothing && throw(OAuthRequiredError("OAuth client_id is not registered"))
    form = Dict{String,String}(
        "grant_type" => "refresh_token",
        "refresh_token" => tokens.refresh_token,
        "client_id" => p.client_id,
    )
    p.client_secret === nothing || (form["client_secret"] = p.client_secret)
    return _token_request(p, form)
end

function current_headers(p::OAuthClientProvider)
    tokens = get_tokens(p.storage)
    if tokens === nothing
        throw(OAuthRequiredError("OAuth authorization required",
                                 authorization_url=authorization_url(p).url))
    end
    if token_expired(tokens)
        refreshed = refresh_tokens!(p)
        refreshed === nothing &&
            throw(OAuthRequiredError("OAuth token expired and cannot be refreshed"))
        tokens = refreshed
    end
    return Dict{String,String}("Authorization" => "Bearer $(tokens.access_token)")
end

function refresh_auth!(p::OAuthClientProvider)
    tokens = get_tokens(p.storage)
    tokens === nothing && return false
    refreshed = refresh_tokens!(p)
    return refreshed !== nothing
end

function auth_required_error(p::OAuthClientProvider)
    try
        url = authorization_url(p).url
        return OAuthRequiredError("OAuth authorization required"; authorization_url=url)
    catch err
        return OAuthRequiredError("OAuth authorization required: $(sprint(showerror, err))")
    end
end

"""Wait for one OAuth loopback callback on `port` (0 = ephemeral)."""
function wait_for_callback(port::Integer=0; expected_state=nothing, timeout::Real=300)
    server = listen(ip"127.0.0.1", Int(port))
    bound_port = getsockname(server)[2]
    result = Channel{Tuple{Symbol,Any}}(1)
    task = @async begin
        try
            socket = accept(server)
            line = readline(socket)
            while true
                header = readline(socket)
                (isempty(header) || header == "\r") && break
            end
            target = match(r"^[A-Z]+ ([^ ]+)", line)
            query = target === nothing ? "" : split(target.captures[1], "?", limit=2)
            params = length(query) == 2 ? HTTP.queryparams(HTTP.URI("?" * query[2])) : Dict{String,String}()
            code = get(params, "code", nothing)
            state = get(params, "state", nothing)
            error = get(params, "error", nothing)
            body = "<html><body>Authorization received. You can close this window.</body></html>"
            write(socket, "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: $(sizeof(body))\r\nConnection: close\r\n\r\n$body")
            flush(socket); close(socket)
            put!(result, (:ok, (code=code, state=state, error=error)))
        catch err
            put!(result, (:error, err))
        finally
            try close(server) catch end
        end
    end
    timer = Timer(_ -> (isready(result) || put!(result, (:timeout, nothing)); close(server)), timeout)
    try
        kind, value = take!(result)
        kind === :ok || (kind === :timeout ? throw(ErrorException("OAuth callback timed out")) : throw(value))
        expected_state === nothing || value.state == expected_state ||
            throw(OAuthRequiredError("OAuth state mismatch; authorization rejected"))
        value.error === nothing || throw(OAuthRequiredError("OAuth authorization failed: $(value.error)"))
        value.code === nothing && throw(OAuthRequiredError("OAuth callback had no code"))
        return (code=String(value.code), state=value.state, port=bound_port)
    finally
        close(timer)
        try close(server) catch end
    end
end
