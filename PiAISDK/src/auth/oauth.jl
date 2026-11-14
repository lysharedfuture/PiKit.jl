const LOG_TAG = "ai_auth_oauth"

import SHA
import Sockets
import Base64

const OAUTH_EXPIRY_MARGIN_MS = 3 * 60 * 1000

struct OAuthProviderSpec
    id::String
    authorize_url::String
    token_url::String
    client_id::String
    scopes::String
    callback_host::String
    callback_port::Int
    callback_path::String
    redirect_uri::String
    copy_code_redirect_uri::Union{Nothing,String}
    token_format::Symbol
end

const OAUTH_PROVIDERS = Dict(
    "anthropic" => OAuthProviderSpec(
        "anthropic",
        "https://claude.ai/oauth/authorize",
        "https://platform.claude.com/v1/oauth/token",
        "9d1c2510-e61b-44d9-88ed-5944d1962f5e",
        "org:create_api_key user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload",
        "127.0.0.1", 53692, "/callback",
        "http://localhost:53692/callback",
        "https://platform.claude.com/oauth/code/callback",
        :json,
    ),
    "openai" => OAuthProviderSpec(
        "openai",
        "https://auth.openai.com/api/accounts/authorize",
        "https://auth.openai.com/api/accounts/oauth/token",
        "dynamic_agent_client",
        "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
        "127.0.0.1", 1455, "/auth/callback",
        "http://127.0.0.1:1455/auth/callback",
        nothing,
        :form,
    ),
)

function oauth_provider(name::AbstractString)
    haskey(OAUTH_PROVIDERS, name) || throw(ArgumentError("unknown OAuth provider: $name (expected anthropic or openai)"))
    return OAUTH_PROVIDERS[String(name)]
end

_base64url_nopad(data::Vector{UInt8}) = replace(Base64.base64encode(data), '+' => '-', '/' => '_', '=' => "")

"""Return a fresh PKCE verifier and its S256 challenge."""
oauth_challenge(verifier::AbstractString) = _base64url_nopad(SHA.sha256(codeunits(verifier)))

function oauth_pkce()
    verifier = _base64url_nopad(rand(UInt8, 32))
    return verifier, oauth_challenge(verifier)
end

"""Build the provider authorization URL for a PKCE login."""
function oauth_authorize_url(provider::AbstractString; state::AbstractString,
                             challenge::AbstractString, redirect_uri=nothing, extra=Dict{String,String}())
    spec = oauth_provider(provider)
    uri = redirect_uri === nothing ? spec.redirect_uri : String(redirect_uri)
    params = Pair{String,String}[
        "client_id" => spec.client_id,
        "response_type" => "code",
        "redirect_uri" => uri,
        "scope" => spec.scopes,
        "state" => String(state),
        "code_challenge" => String(challenge),
        "code_challenge_method" => "S256",
    ]
    append!(params, collect(extra))
    return spec.authorize_url * "?" * join([string(k, "=", _urlencode(v)) for (k, v) in params], "&")
end

function _urlencode(value::AbstractString)
    io = IOBuffer()
    for b in codeunits(value)
        c = Char(b)
        if isletter(c) || isdigit(c) || c in ('-', '.', '_', '~')
            write(io, c)
        else
            write(io, '%', uppercase(string(b, base=16, pad=2)))
        end
    end
    return String(take!(io))
end

"""
    oauth_parse_input(input) -> (code, state, client_id)

Parse a pasted `code#state`, `code=...&state=...`, or full callback URL.
"""
function oauth_parse_input(input::AbstractString)
    value = strip(input)
    isempty(value) && return (nothing, nothing, nothing)
    if startswith(value, "http://") || startswith(value, "https://")
        query = split(value, '?'; limit=2)
        params = length(query) == 2 ? query[2] : ""
        pairs = Dict{String,String}()
        for part in split(params, '&')
            kv = split(part, '='; limit=2)
            length(kv) == 2 && (pairs[_urldecode(kv[1])] = _urldecode(kv[2]))
        end
        return (get(pairs, "code", nothing), get(pairs, "state", nothing), get(pairs, "client_id", nothing))
    end
    if occursin('#', value)
        parts = split(value, '#'; limit=2)
        return (parts[1], parts[2], nothing)
    end
    if occursin("code=", value)
        pairs = Dict{String,String}()
        for part in split(value, '&')
            kv = split(part, '='; limit=2)
            length(kv) == 2 && (pairs[kv[1]] = kv[2])
        end
        return (get(pairs, "code", value), get(pairs, "state", nothing), get(pairs, "client_id", nothing))
    end
    return (value, nothing, nothing)
end

function _urldecode(value::AbstractString)
    value = replace(value, '+' => ' ')
    io = IOBuffer()
    i = firstindex(value)
    while i <= lastindex(value)
        c = value[i]
        if c == '%' && i + 2 <= lastindex(value)
            hex = value[nextind(value, i):nextind(value, i, 2)]
            byte = try
                parse(UInt8, hex; base=16)
            catch err
                @debug "invalid percent escape in OAuth input" _group=LOG_TAG hex=hex exception=(err, catch_backtrace())
                nothing
            end
            if byte !== nothing
                write(io, byte)
                i = nextind(value, i, 3)
                continue
            end
        end
        write(io, c)
        i = nextind(value, i)
    end
    return String(take!(io))
end

function _oauth_token_request(spec::OAuthProviderSpec, body::Dict{String,Any}; timeout_ms=60_000)
    headers = Dict{String,String}("accept" => "application/json", "user-agent" => "pikit/0.1.0")
    payload = if spec.token_format == :json
        headers["content-type"] = "application/json"
        json_write(body)
    else
        headers["content-type"] = "application/x-www-form-urlencoded"
        join([string(k, "=", _urlencode(string(v))) for (k, v) in body], "&")
    end
    response = HTTP.request("POST", spec.token_url; headers=headers, body=payload, retry=false,
                            status_exception=false, readtimeout=timeout_ms, connect_timeout=30_000)
    if response.status < 200 || response.status >= 300
        throw(ErrorException("OAuth token endpoint returned HTTP $(response.status): $(first(String(copy(response.body)), 1000))"))
    end
    parsed = json_parse(String(copy(response.body)))
    access = get(parsed, "access_token", nothing)
    access isa AbstractString || throw(ErrorException("OAuth token response is missing access_token"))
    return parsed
end

function _oauth_entry(parsed, client_id::AbstractString)
    expires_in = get(parsed, "expires_in", 3600)
    expires = time_millis() + Int(expires_in) * 1000 - OAUTH_EXPIRY_MARGIN_MS
    entry = Dict{String,Any}(
        "type" => "oauth",
        "access" => String(parsed["access_token"]),
        "expires" => expires,
        "client_id" => String(client_id),
    )
    refresh = get(parsed, "refresh_token", nothing)
    refresh isa AbstractString && (entry["refresh"] = refresh)
    return entry
end

"""Exchange an authorization code for tokens."""
function oauth_exchange(provider::AbstractString, code::AbstractString, verifier::AbstractString;
                        state=nothing, redirect_uri=nothing, client_id=nothing, timeout_ms=60_000)
    spec = oauth_provider(provider)
    cid = client_id === nothing ? spec.client_id : String(client_id)
    body = Dict{String,Any}("grant_type" => "authorization_code", "code" => String(code),
                            "client_id" => cid, "code_verifier" => String(verifier),
                            "redirect_uri" => redirect_uri === nothing ? spec.redirect_uri : String(redirect_uri))
    state === nothing || (body["state"] = String(state))
    parsed = _oauth_token_request(spec, body; timeout_ms=timeout_ms)
    return _oauth_entry(parsed, cid)
end

"""Refresh an expired OAuth credential and return a new entry."""
function oauth_refresh(provider::AbstractString, refresh_token::AbstractString; client_id=nothing, timeout_ms=60_000)
    spec = oauth_provider(provider)
    cid = client_id === nothing ? spec.client_id : String(client_id)
    parsed = _oauth_token_request(spec, Dict{String,Any}(
        "grant_type" => "refresh_token", "refresh_token" => String(refresh_token), "client_id" => cid);
        timeout_ms=timeout_ms)
    entry = _oauth_entry(parsed, cid)
    haskey(entry, "refresh") || (entry["refresh"] = String(refresh_token))
    return entry
end

"""
    oauth_access_token(provider; agent_dir) -> String

Return a usable access token for `provider`, refreshing an expired OAuth
credential once under the per-provider write lock. A failed refresh raises an
error and leaves the stored credential untouched.
"""
function oauth_access_token(provider::AbstractString; agent_dir=auth_agent_dir())
    provider = String(provider)
    entry = auth_get(provider; agent_dir=agent_dir)
    entry === nothing && throw(ErrorException("No credential stored for $provider; run `pikit auth login $provider`"))
    typ = String(get(entry, "type", ""))
    typ == "api_key" && return String(entry["key"])
    typ == "oauth" || throw(ErrorException("Unsupported credential type for $provider: $typ"))
    expires = get(entry, "expires", 0)
    expires isa Number && time_millis() + OAUTH_EXPIRY_MARGIN_MS < Int(expires) &&
        return String(entry["access"])
    refresh = get(entry, "refresh", nothing)
    refresh isa AbstractString ||
        throw(ErrorException("$provider OAuth credential expired and has no refresh token; run `pikit auth login $provider` again"))
    dir = _ensure_auth_dir(agent_dir)
    path = auth_store_path(; agent_dir=dir)
    token = nothing
    _with_auth_lock(provider, dir) do
        current = auth_get(provider; agent_dir=dir)
        current isa AbstractDict || throw(ErrorException("$provider credential disappeared during refresh"))
        exp = get(current, "expires", 0)
        if exp isa Number && time_millis() + OAUTH_EXPIRY_MARGIN_MS < Int(exp)
            token = String(current["access"])
            return
        end
        refreshed = oauth_refresh(provider, String(current["refresh"]); client_id=get(current, "client_id", nothing))
        _auth_write_locked!(provider, refreshed, path)
        token = String(refreshed["access"])
    end
    token === nothing && throw(ErrorException("$provider token refresh failed"))
    return token
end

function _callback_html(status::Int, message::String)
    body = "<!doctype html><meta charset=\"utf-8\"><title>PiKit</title><h1>$message</h1>"
    return "HTTP/1.1 $status OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: $(sizeof(body))\r\nConnection: close\r\n\r\n$body"
end

function _serve_callback(spec::OAuthProviderSpec, state::String, port::Int)
    server = try
        Sockets.listen(Sockets.IPv4(spec.callback_host), port)
    catch err
        port == 0 && rethrow()
        @warn "OAuth callback port unavailable, using a free port" _group=LOG_TAG port=port
        Sockets.listen(Sockets.IPv4(spec.callback_host), 0)
    end
    actual_port = Sockets.getsockname(server).port
    result = Channel{Any}(1)
    @async begin
        try
            sock = Sockets.accept(server)
            try
                request = String(readuntil(sock, "\r\n\r\n"))
                target = split(split(request, "\r\n"; limit=2)[1], ' ')[2]
                query = occursin('?', target) ? split(target, '?'; limit=2)[2] : ""
                params = Dict{String,String}()
                for part in split(query, '&')
                    kv = split(part, '='; limit=2)
                    length(kv) == 2 && (params[_urldecode(kv[1])] = _urldecode(kv[2]))
                end
                ok = get(params, "state", "") == state && haskey(params, "code")
                write(sock, _callback_html(ok ? 200 : 400,
                    ok ? "Authorization complete. You can close this tab." : "Authorization failed."))
                put!(result, params)
            finally
                close(sock)
            end
        catch err
            put!(result, err)
        finally
            try
                close(server)
            catch err
                @debug "OAuth callback server close failed" _group=LOG_TAG exception=(err, catch_backtrace())
            end
        end
    end
    return result, actual_port
end

function _wait_callback(result::Channel, timeout_ms::Int)
    deadline = time() + timeout_ms / 1000
    while time() < deadline
        isready(result) && return take!(result)
        sleep(0.1)
    end
    throw(ErrorException("OAuth callback timed out after $(div(timeout_ms, 1000)) seconds; rerun with `pikit auth login <provider> --manual` and paste the callback URL"))
end

function _open_browser(url::String)
    try
        if Sys.iswindows()
            run(`cmd /c start "" $url`; wait=false)
        elseif Sys.isapple()
            run(`open $url`; wait=false)
        else
            run(`xdg-open $url`; wait=false)
        end
        return true
    catch err
        @warn "unable to open browser" _group=LOG_TAG exception=(err, catch_backtrace())
        return false
    end
end

"""
    oauth_login(provider; manual=false, open_browser=true, agent_dir, timeout_ms=300000)

Run the PKCE login flow, store the credential, and return the stored entry.
When the callback port cannot be used, the returned authorization URL contains
the fallback port; the CLI prints it for manual completion.
"""
function oauth_login(provider::AbstractString; manual::Bool=false, open_browser::Bool=true,
                     agent_dir=auth_agent_dir(), timeout_ms::Int=300_000)
    spec = oauth_provider(provider)
    verifier, challenge = oauth_pkce()
    state = _base64url_nopad(rand(UInt8, 24))
    result = nothing
    port = spec.callback_port
    redirect = spec.redirect_uri
    if !manual
        try
            result, port = _serve_callback(spec, state, spec.callback_port)
        catch err
            throw(ErrorException("cannot listen for the OAuth callback on port $(spec.callback_port): $(sprint(showerror, err)); rerun with `--manual` to paste the callback URL"))
        end
        if port != spec.callback_port
            redirect = startswith(spec.redirect_uri, "http://localhost") ?
                "http://localhost:$port" * spec.callback_path :
                "http://127.0.0.1:$port" * spec.callback_path
        end
    else
        redirect = spec.copy_code_redirect_uri === nothing ? spec.redirect_uri : spec.copy_code_redirect_uri
    end
    url = oauth_authorize_url(spec.id; state=state, challenge=challenge, redirect_uri=redirect)
    println(stdout, "Open this URL to authorize $(spec.id):\n$url")
    open_browser && _open_browser(url)
    code = nothing
    client_id = nothing
    if manual
        print(stdout, spec.copy_code_redirect_uri === nothing ?
              "Paste the callback URL: " : "Paste the authorization code (code#state): ")
        flush(stdout)
        input = readline(stdin)
        code, pasted_state, client_id = oauth_parse_input(input)
        code === nothing && throw(ArgumentError("No authorization code provided"))
        if pasted_state !== nothing && pasted_state != state
            throw(ArgumentError("OAuth state mismatch"))
        end
    else
        params = _wait_callback(result, timeout_ms)
        params isa Exception && throw(params)
        get(params, "state", "") == state || throw(ArgumentError("OAuth state mismatch"))
        code = get(params, "code", nothing)
        client_id = get(params, "client_id", nothing)
        code === nothing && throw(ArgumentError("OAuth callback did not include a code"))
    end
    entry = oauth_exchange(spec.id, code, verifier; state=state, redirect_uri=redirect,
                           client_id=client_id)
    auth_write!(spec.id, entry; agent_dir=agent_dir)
    return entry
end
