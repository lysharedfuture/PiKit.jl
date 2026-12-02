const LOG_TAG = "coding_mcp"

const MCP_RESOURCE_TOOL_NAMES = ("list_mcp_resources", "list_mcp_resource_templates", "read_mcp_resource")

function _expand_mcp_value(value::AbstractString)
    return replace(String(value), r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}" =>
        m -> get(ENV, m.captures[1], ""))
end

function _mcp_relative_path(cwd::String, path::AbstractString)
    isabspath(path) ? String(path) : joinpath(cwd, String(path))
end

mutable struct AgentTokenStorage <: PiMCP.TokenStorage
    path::String
    server::String
    lock::ReentrantLock
end

function _token_json(tokens::PiMCP.OAuthTokens)
    return Dict{String,Any}(
        "access_token" => tokens.access_token,
        "refresh_token" => tokens.refresh_token,
        "expires_at" => tokens.expires_at === nothing ? nothing : string(tokens.expires_at),
        "token_type" => tokens.token_type,
        "scope" => tokens.scope,
    )
end

function _read_mcp_auth(path::String)
    isfile(path) || return Dict{String,Any}()
    try
        data = json_parse(read(path, String))
        return data isa AbstractDict ? Dict{String,Any}(String(k) => v for (k, v) in data) :
                                       Dict{String,Any}()
    catch err
        @warn "unable to read MCP auth store" _group=LOG_TAG path=path exception=(err, catch_backtrace())
        return Dict{String,Any}()
    end
end

function _write_mcp_auth(path::String, data::AbstractDict)
    mkpath(dirname(path))
    try
        chmod(dirname(path), 0o700)
    catch err
        @debug "unable to set MCP auth dir mode" _group=LOG_TAG exception=(err, catch_backtrace())
    end
    tmp = path * ".tmp"
    open(tmp, "w") do io
        write(io, PiAISDK.json_write(data))
    end
    chmod(tmp, 0o600)
    mv(tmp, path; force=true)
    return nothing
end

function PiMCP.get_tokens(storage::AgentTokenStorage)
    lock(storage.lock) do
        entry = get(_read_mcp_auth(storage.path), storage.server, nothing)
        entry isa AbstractDict || return nothing
        access = get(entry, "access_token", nothing)
        access isa AbstractString || return nothing
        expires = get(entry, "expires_at", nothing)
        expires_at = if expires isa AbstractString
            try
                DateTime(expires, dateformat"yyyy-mm-ddTHH:MM:SS.sssZ")
            catch err
                @debug "unable to parse MCP token expiry" _group=LOG_TAG exception=(err, catch_backtrace())
                nothing
            end
        else
            nothing
        end
        return PiMCP.OAuthTokens(String(access);
            refresh_token=get(entry, "refresh_token", nothing),
            expires_at=expires_at,
            token_type=something(get(entry, "token_type", nothing), "Bearer"),
            scope=get(entry, "scope", nothing))
    end
end

function PiMCP.set_tokens!(storage::AgentTokenStorage, tokens::PiMCP.OAuthTokens)
    lock(storage.lock) do
        data = _read_mcp_auth(storage.path)
        data[storage.server] = _token_json(tokens)
        _write_mcp_auth(storage.path, data)
    end
    return tokens
end

function PiMCP.clear_tokens!(storage::AgentTokenStorage)
    lock(storage.lock) do
        data = _read_mcp_auth(storage.path)
        delete!(data, storage.server)
        _write_mcp_auth(storage.path, data)
    end
    return nothing
end

"""
    mcp_oauth_provider(agent_dir, name, server_url, oauth_config) -> OAuthClientProvider

Build an OAuth provider whose tokens are stored in `agent_dir/mcp-auth.json`.
"""
function mcp_oauth_provider(agent_dir::String, name::String, server_url::String,
                            oauth::AbstractDict)
    callback_port = get(oauth, "callbackPort", nothing)
    callback_url = get(oauth, "callbackUrl", nothing)
    redirect = callback_url isa AbstractString ? String(callback_url) :
        "http://127.0.0.1:$(callback_port === nothing ? 0 : callback_port)/callback"
    storage = AgentTokenStorage(joinpath(agent_dir, "mcp-auth.json"), name, ReentrantLock())
    return PiMCP.OAuthClientProvider(
        server_url=server_url,
        metadata_url=get(oauth, "authServerMetadataUrl", nothing),
        client_id=get(oauth, "clientId", nothing),
        client_secret=get(oauth, "clientSecret", nothing),
        redirect_uri=redirect,
        scope=get(oauth, "scope", nothing),
        storage=storage)
end

_mcp_oauth_provider(s::AgentSession, name::String, server_url::String, oauth::AbstractDict) =
    mcp_oauth_provider(s.agent_dir, name, server_url, oauth)

"""
    mcp_sign_in(settings, name; agent_dir=default_agent_dir(), open_browser=nothing)

Run the OAuth authorization-code + PKCE flow for `mcpServers[name]`. Prints
the authorization URL, waits for the loopback callback, stores tokens in
`\$agent_dir/mcp-auth.json` (0600), and returns the tokens.
"""
function mcp_sign_in(settings::AbstractDict, name::AbstractString;
                     agent_dir::String=default_agent_dir(), open_browser=nothing)
    servers = get(settings, "mcpServers", nothing)
    servers isa AbstractDict && haskey(servers, name) ||
        throw(ArgumentError("MCP server not configured: $(name)"))
    cfg = PiMCP.validate_server_config(String(name), servers[name])
    PiMCP.is_valid(cfg) || throw(ArgumentError(cfg.error))
    cfg.kind == :http || throw(ArgumentError("MCP server $(name) is not an HTTP server"))
    oauth = get(cfg.config, "oauth", nothing)
    oauth isa AbstractDict || throw(ArgumentError("MCP server $(name) has no oauth configuration"))
    provider = mcp_oauth_provider(agent_dir, String(name), String(cfg.config["url"]), oauth)
    auth = PiMCP.authorization_url(provider)
    println(stderr, "Open this URL to authorize MCP server $(name):")
    println(stderr, auth.url)
    open_browser === nothing || open_browser(auth.url)
    port = 0
    if oauth isa AbstractDict
        callback_url = get(oauth, "callbackUrl", nothing)
        if callback_url isa AbstractString
            m = match(r":(\d+)", callback_url)
            m === nothing || (port = parse(Int, m.captures[1]))
        end
        callback_port = get(oauth, "callbackPort", nothing)
        callback_port isa Integer && (port = callback_port)
    end
    callback = PiMCP.wait_for_callback(port; expected_state=auth.state)
    return PiMCP.complete_authorization!(provider, callback.code; state=callback.state,
                                         expected_state=auth.state)
end

function _mcp_tool_result(s::AgentSession, server::String, result)
    blocks = PiMCP.to_mcp_model_content(server, result;
        save_output=(data, ext) -> begin
            dir = joinpath(s.agent_dir, "mcp-output")
            mkpath(dir)
            try
                chmod(dir, 0o700)
            catch err
                @debug "unable to set MCP output dir mode" _group=LOG_TAG exception=(err, catch_backtrace())
            end
            path = joinpath(dir, string(uuid4()) * ext)
            open(path, "w") do io
                write(io, data)
            end
            chmod(path, 0o600)
            return path
        end,
        read_resource_tool="read_mcp_resource")
    limited = PiMCP.limit_mcp_content(blocks; save_output=(data, ext) -> begin
        dir = joinpath(s.agent_dir, "mcp-output")
        mkpath(dir)
        try
            chmod(dir, 0o700)
        catch err
            @debug "unable to set MCP output dir mode" _group=LOG_TAG exception=(err, catch_backtrace())
        end
        path = joinpath(dir, string(uuid4()) * ext)
        open(path, "w") do io
            write(io, data)
        end
        chmod(path, 0o600)
        return path
    end)
    content = PiAISDK.AbstractContent[]
    for block in limited.content
        if block isa PiMCP.McpImageContent
            push!(content, PiAISDK.ImageContent(block.data, block.mime_type))
        else
            push!(content, PiAISDK.TextContent(block.text))
        end
    end
    return PiAgentCore.ToolResult(content;
        details=Dict{String,Any}("mcp" => result, "full_output_path" => limited.full_output_path),
        structured_content=get(result, "structuredContent", nothing),
        is_error=Bool(get(result, "isError", false)))
end

function _mcp_tool(s::AgentSession, server::String, client::PiMCP.McpClient,
                   remote::AbstractDict, timeout_ms::Int)
    name = get(remote, "name", nothing)
    name isa AbstractString || return nothing
    description = something(get(remote, "description", nothing), "MCP tool $(name) from $(server)")
    schema = PiMCP.normalize_mcp_input_schema(get(remote, "inputSchema", Dict{String,Any}()))
    remote_name = String(name)
    output_schema = get(remote, "outputSchema", nothing)
    return PiAgentCore.Tool(
        PiMCP.create_mcp_tool_name(server, remote_name;
            is_taken=n -> any(t -> t.name == n, s.tools)),
        description, schema,
        function (tool_call_id, args, signal, on_update)
            progress = params -> begin
                message = get(params, "message", nothing)
                message isa AbstractString || (message = "MCP progress $(get(params, "progress", ""))")
                on_update(PiAgentCore.ToolResult(PiAISDK.TextContent(String(message))))
            end
            options = PiMCP.McpRequestOptions(timeout_ms=timeout_ms, signal=signal,
                                              on_progress=progress)
            result = PiMCP.call_tool(client, remote_name; arguments=args, options=options)
            return _mcp_tool_result(s, server, result)
        end;
        label="MCP $(server)/$(remote_name)",
        output_schema=output_schema isa AbstractDict ? Dict{String,Any}(String(k) => v for (k, v) in output_schema) : nothing)
end

function _register_mcp_resources!(s::AgentSession)
    isempty(s.mcp_clients) && return nothing
    s.tools = filter(t -> t.name ∉ MCP_RESOURCE_TOOL_NAMES, s.tools)

    list_params = Dict{String,Any}("type" => "object", "properties" => Dict{String,Any}(
        "server" => Dict{String,Any}("type" => "string"),
        "cursor" => Dict{String,Any}("type" => "string")))
    read_params = Dict{String,Any}("type" => "object", "required" => ["uri"],
        "properties" => Dict{String,Any}(
            "uri" => Dict{String,Any}("type" => "string"),
            "server" => Dict{String,Any}("type" => "string")))
    push!(s.tools, PiAgentCore.Tool("list_mcp_resources",
        "List resources from connected MCP servers.", list_params,
        (id, args, signal, on_update) -> begin
            result = Dict{String,Any}("resources" => Any[], "errors" => Any[])
            for entry in s.mcp_clients
                filter_server = get(args, "server", nothing)
                filter_server !== nothing && filter_server != entry.name && continue
                try
                    append!(result["resources"], PiMCP.list_resources(entry.client))
                catch err
                    push!(result["errors"], Dict("server" => entry.name, "error" => sprint(showerror, err)))
                end
            end
            PiAgentCore.ToolResult(PiAISDK.TextContent(PiAISDK.json_write(result));
                details=result, structured_content=result)
        end; label="MCP resources", execution_mode=:parallel))
    push!(s.tools, PiAgentCore.Tool("list_mcp_resource_templates",
        "List resource templates from connected MCP servers.", list_params,
        (id, args, signal, on_update) -> begin
            result = Dict{String,Any}("resourceTemplates" => Any[], "errors" => Any[])
            for entry in s.mcp_clients
                filter_server = get(args, "server", nothing)
                filter_server !== nothing && filter_server != entry.name && continue
                try
                    append!(result["resourceTemplates"], PiMCP.list_resource_templates(entry.client))
                catch err
                    push!(result["errors"], Dict("server" => entry.name, "error" => sprint(showerror, err)))
                end
            end
            PiAgentCore.ToolResult(PiAISDK.TextContent(PiAISDK.json_write(result));
                details=result, structured_content=result)
        end; label="MCP resource templates", execution_mode=:parallel))
    push!(s.tools, PiAgentCore.Tool("read_mcp_resource",
        "Read one MCP resource by URI.", read_params,
        (id, args, signal, on_update) -> begin
            uri = get(args, "uri", nothing)
            uri isa AbstractString || return PiAgentCore.ToolResult(PiAISDK.TextContent("uri is required"); is_error=true)
            contents = Any[]
            errors = Any[]
            for entry in s.mcp_clients
                filter_server = get(args, "server", nothing)
                filter_server !== nothing && filter_server != entry.name && continue
                try
                    push!(contents, PiMCP.read_resource(entry.client, uri))
                catch err
                    push!(errors, Dict("server" => entry.name, "error" => sprint(showerror, err)))
                end
            end
            result = Dict{String,Any}("contents" => contents, "errors" => errors)
            PiAgentCore.ToolResult(PiAISDK.TextContent(PiAISDK.json_write(result));
                details=result, structured_content=result,
                is_error=isempty(contents) && !isempty(errors))
        end; label="Read MCP resource", execution_mode=:parallel))
    return nothing
end

"""
    attach_mcp!(s::AgentSession) -> Nothing

Connect enabled `mcpServers` entries, register their tools, resources tools and
prompt metadata. A failing server is logged and disabled; it never fails the
session. With no configuration no process is started.
"""
function attach_mcp!(s::AgentSession)
    servers = get(s.settings, "mcpServers", nothing)
    servers isa AbstractDict || return nothing
    for (raw_name, raw_config) in servers
        name = String(raw_name)
        cfg = PiMCP.validate_server_config(name, raw_config)
        if !PiMCP.is_valid(cfg)
            @warn "invalid MCP server config" _group=LOG_TAG server=name error=cfg.error
            continue
        end
        get(cfg.config, "enabled", true) === false && continue
        timeout_s = get(cfg.config, "timeout", 30)
        timeout_ms = round(Int, timeout_s * 1000)
        client = PiMCP.McpClient(PiMCP.McpClientOptions(name="pikit", version="0.3.0",
                                                         request_timeout_ms=timeout_ms))
        transport = nothing
        try
            if cfg.kind == :stdio
                command = String(cfg.config["command"])
                args = String[String(a) for a in get(cfg.config, "args", String[])]
                env = Dict{String,String}(String(k) => _expand_mcp_value(v)
                    for (k, v) in get(cfg.config, "env", Dict()))
                cwd = get(cfg.config, "cwd", nothing)
                transport = PiMCP.StdioTransport(command=command, args=args,
                    cwd=cwd === nothing ? nothing : _mcp_relative_path(s.cwd, cwd),
                    env=env, inherit_env=true,
                    on_stderr=chunk -> @debug "MCP stderr" _group=LOG_TAG server=name chunk=chunk)
            else
                headers = Dict{String,String}(String(k) => _expand_mcp_value(v)
                    for (k, v) in get(cfg.config, "headers", Dict()))
                auth_provider = nothing
                oauth = get(cfg.config, "oauth", nothing)
                if oauth isa AbstractDict
                    auth_provider = _mcp_oauth_provider(s, name, String(cfg.config["url"]), oauth)
                end
                transport = PiMCP.StreamableHttpTransport(url=String(cfg.config["url"]),
                    headers=headers, auth_provider=auth_provider)
            end
            PiMCP.connect!(client, transport)
        catch err
            @warn "MCP server failed; disabled" _group=LOG_TAG server=name exception=(err, catch_backtrace())
            try
                PiMCP.close!(client)
            catch close_err
                @debug "closing failed MCP client failed" _group=LOG_TAG exception=(close_err, catch_backtrace())
            end
            continue
        end
        entry = (name=name, client=client, config=cfg.config, timeout_ms=timeout_ms)
        push!(s.mcp_clients, entry)
        try
            for remote in PiMCP.list_tools(client)
                tool = _mcp_tool(s, name, client, remote, timeout_ms)
                tool === nothing || push!(s.tools, tool)
            end
        catch err
            @warn "MCP tools/list failed" _group=LOG_TAG server=name exception=(err, catch_backtrace())
        end
        try
            s.mcp_prompts[name] = PiMCP.list_prompts(client)
        catch err
            @debug "MCP prompts/list unavailable" _group=LOG_TAG server=name exception=(err, catch_backtrace())
            s.mcp_prompts[name] = Any[]
        end
    end
    _register_mcp_resources!(s)
    return nothing
end

"""
    close_mcp!(s::AgentSession)

Close every connected MCP client and clear prompt metadata.
"""
function close_mcp!(s::AgentSession)
    for entry in s.mcp_clients
        try
            PiMCP.close!(entry.client)
        catch err
            @warn "closing MCP client failed" _group=LOG_TAG server=entry.name exception=(err, catch_backtrace())
        end
    end
    empty!(s.mcp_clients)
    empty!(s.mcp_prompts)
    return nothing
end

"""
    expand_mcp_prompt(s, text) -> String

Expand `/mcp:prompt <server> <name> [args]` into a `<mcp_prompt>` block. Other
text is returned unchanged. Unknown servers or prompts raise `ArgumentError`.
"""
function expand_mcp_prompt(s::AgentSession, text::AbstractString)
    startswith(strip(text), "/mcp:prompt ") || return String(text)
    parts = split(strip(text), r"\s+"; limit=4)
    length(parts) >= 3 || throw(ArgumentError("usage: /mcp:prompt <server> <name> [args]"))
    server, name = parts[2], parts[3]
    user_args = length(parts) >= 4 ? parts[4] : ""
    entry = findfirst(e -> e.name == server, s.mcp_clients)
    entry === nothing && throw(ArgumentError("unknown MCP server: $(server)"))
    arguments = isempty(user_args) ? nothing : Dict{String,Any}("input" => user_args)
    result = PiMCP.get_prompt(s.mcp_clients[entry].client, name; arguments=arguments)
    messages = get(result, "messages", Any[])
    parts_out = String[]
    for message in messages
        content = get(message, "content", nothing)
        if content isa AbstractDict && get(content, "type", nothing) == "text"
            push!(parts_out, String(get(content, "text", "")))
        elseif content isa AbstractVector
            for block in content
                block isa AbstractDict && get(block, "type", nothing) == "text" &&
                    push!(parts_out, String(get(block, "text", "")))
            end
        end
    end
    body = join(parts_out, "\n\n")
    isempty(user_args) || (body *= "\n\nArguments: " * user_args)
    return "<mcp_prompt server=\"$(server)\" name=\"$(name)\">\n$(body)\n</mcp_prompt>"
end
