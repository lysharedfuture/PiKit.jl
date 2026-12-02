const LOG_TAG = "mcp_client"

const DEFAULT_REQUEST_TIMEOUT_MS = 30_000
const MAX_LIST_PAGES = 1_000

Base.@kwdef struct McpClientOptions
    name::String = "pikit"
    version::String = "0.3.0"
    title::Union{Nothing,String} = nothing
    capabilities::Dict{String,Any} = Dict{String,Any}()
    protocol_version::String = LATEST_PROTOCOL_VERSION
    request_timeout_ms::Int = DEFAULT_REQUEST_TIMEOUT_MS
    roots::Any = nothing
end

struct McpRequestOptions
    timeout_ms::Union{Nothing,Int}
    on_progress::Any
    signal::Any
end
McpRequestOptions(; timeout_ms=nothing, on_progress=nothing, signal=nothing) =
    McpRequestOptions(timeout_ms === nothing ? nothing : Int(timeout_ms), on_progress, signal)

mutable struct PendingRequest
    channel::Channel{Tuple{Symbol,Any}}
    timeout_ms::Int
    deadline::Float64
    cancellable::Bool
    on_progress::Any
    progress_token::Any
end

mutable struct McpClient
    options::McpClientOptions
    state::Symbol
    transport::Union{Nothing,AbstractTransport}
    next_request_id::Int
    server_info::Union{Nothing,Dict{String,Any}}
    server_capabilities::Union{Nothing,Dict{String,Any}}
    instructions::Union{Nothing,String}
    protocol_version::Union{Nothing,String}
    pending::Dict{String,PendingRequest}
    progress_requests::Dict{String,String}
    request_handlers::Dict{String,Function}
    notification_listeners::Dict{String,Vector{Function}}
    error_listeners::Vector{Function}
    close_listeners::Vector{Function}
    disposers::Vector{Function}
    lock::ReentrantLock
    close_emitted::Bool
end

function McpClient(options::McpClientOptions=McpClientOptions())
    client = McpClient(options, :idle, nothing, 1, nothing, nothing, nothing, nothing,
                       Dict{String,PendingRequest}(), Dict{String,String}(),
                       Dict{String,Function}(), Dict{String,Vector{Function}}(),
                       Function[], Function[], Function[], ReentrantLock(), false)
    client.request_handlers["ping"] = _ -> Dict{String,Any}()
    if options.roots !== nothing
        client.request_handlers["roots/list"] = _ -> Dict{String,Any}(
            "roots" => options.roots isa Function ? options.roots() : options.roots,
        )
    end
    return client
end

connection_state(c::McpClient) = c.state
server_info(c::McpClient) = c.server_info
server_capabilities(c::McpClient) = c.server_capabilities
instructions(c::McpClient) = c.instructions
negotiated_protocol_version(c::McpClient) = c.protocol_version

function set_request_handler!(c::McpClient, method::AbstractString, handler::Function)
    c.request_handlers[String(method)] = handler
    return () -> delete!(c.request_handlers, String(method))
end

function on_notification(c::McpClient, method::AbstractString, listener::Function)
    list = get!(c.notification_listeners, String(method), Function[])
    push!(list, listener)
    return () -> begin
        idx = findfirst(x -> x === listener, list)
        idx === nothing || deleteat!(list, idx)
    end
end

function on_error(c::McpClient, listener::Function)
    push!(c.error_listeners, listener)
    return () -> begin
        idx = findfirst(x -> x === listener, c.error_listeners)
        idx === nothing || deleteat!(c.error_listeners, idx)
    end
end

function on_close(c::McpClient, listener::Function)
    push!(c.close_listeners, listener)
    return () -> begin
        idx = findfirst(x -> x === listener, c.close_listeners)
        idx === nothing || deleteat!(c.close_listeners, idx)
    end
end

function _emit_client_error(c::McpClient, err)
    for listener in copy(c.error_listeners)
        try
            listener(err)
        catch listener_err
            @error "MCP client error listener failed" _group=LOG_TAG exception=(listener_err, catch_backtrace())
        end
    end
    return nothing
end

function _mark_closed!(c::McpClient, err)
    lock(c.lock) do
        c.state = :closed
        for (id, pending) in collect(c.pending)
            delete!(c.pending, id)
            isready(pending.channel) || put!(pending.channel, (:error, err))
        end
        empty!(c.progress_requests)
        if c.close_emitted
            return nothing
        end
        c.close_emitted = true
    end
    for listener in copy(c.close_listeners)
        try
            listener()
        catch listener_err
            @error "MCP client close listener failed" _group=LOG_TAG exception=(listener_err, catch_backtrace())
        end
    end
    return nothing
end

function connect!(c::McpClient, transport::AbstractTransport)
    c.state == :idle || throw(ArgumentError("Cannot connect MCP client in $(c.state) state"))
    c.state = :connecting
    c.transport = transport
    c.disposers = Function[
        on_message(transport, message -> _handle_message!(c, message)),
        on_error(transport, err -> _emit_client_error(c, err)),
        on_close(transport, () -> _mark_closed!(c, McpConnectionClosedError())),
    ]
    try
        start!(transport)
        capabilities = copy(c.options.capabilities)
        if c.options.roots !== nothing && !haskey(capabilities, "roots")
            capabilities["roots"] = Dict{String,Any}()
        end
        params = init_params(protocol_version=c.options.protocol_version,
                             capabilities=capabilities, name=c.options.name,
                             version=c.options.version, title=c.options.title)
        result = validate_initialize_result(_request(c, "initialize", params,
                                                     McpRequestOptions(); allow_connecting=true))
        version = String(result["protocolVersion"])
        version in SUPPORTED_PROTOCOL_VERSIONS ||
            throw(ErrorException("MCP server selected unsupported protocol version $(version)"))
        c.protocol_version = version
        c.server_info = json_object(result["serverInfo"])
        c.server_capabilities = json_object(result["capabilities"])
        c.instructions = get(result, "instructions", nothing)
        _notify(c, "notifications/initialized", nothing; allow_connecting=true)
        c.state = :connected
        @info "MCP connected" _group=LOG_TAG server=get(c.server_info, "name", "unknown") protocol=version
        return result
    catch err
        try
            close!(c)
        catch close_err
            @debug "closing failed MCP connection failed" _group=LOG_TAG exception=(close_err, catch_backtrace())
        end
        rethrow()
    end
end

function _require_transport(c::McpClient, allow_connecting::Bool)
    transport = c.transport
    if transport !== nothing && (c.state == :connected || (allow_connecting && c.state == :connecting))
        return transport
    end
    throw(McpConnectionClosedError("MCP client is $(c.state)"))
end

function request(c::McpClient, method::AbstractString, params=nothing,
                 options::McpRequestOptions=McpRequestOptions())
    return _request(c, method, params, options)
end

function _request(c::McpClient, method::AbstractString, params, options::McpRequestOptions;
                  allow_connecting::Bool=false)
    transport = _require_transport(c, allow_connecting)
    signal_aborted(options.signal) && throw(McpAbortError())
    id = c.next_request_id
    c.next_request_id += 1
    timeout_ms = something(options.timeout_ms, c.options.request_timeout_ms)
    progress_token = options.on_progress === nothing ? nothing : id
    request_params = params
    if progress_token !== nothing
        base = params isa AbstractDict ? Dict{String,Any}(params) : Dict{String,Any}()
        meta = base isa AbstractDict && get(base, "_meta", nothing) isa AbstractDict ?
               Dict{String,Any}(base["_meta"]) : Dict{String,Any}()
        meta["progressToken"] = progress_token
        base["_meta"] = meta
        request_params = base
    end
    pending = PendingRequest(Channel{Tuple{Symbol,Any}}(1), timeout_ms,
                             time() + timeout_ms / 1000, String(method) != "initialize",
                             options.on_progress, progress_token)
    key = canonical_id(id)
    lock(c.lock) do
        c.pending[key] = pending
        progress_token === nothing || (c.progress_requests[canonical_id(progress_token)] = key)
    end
    message = rpc_request(id, method, request_params)
    try
        send!(transport, message; options=SendOptions(signal=options.signal))
    catch err
        _remove_pending!(c, key)
        rethrow()
    end
    result = _wait_pending(c, key, pending, options.signal)
    if result[1] === :error
        throw(result[2])
    end
    return result[2]
end

function _wait_pending(c::McpClient, key::String, pending::PendingRequest, signal)
    while true
        if isready(pending.channel)
            return take!(pending.channel)
        end
        if signal_aborted(signal)
            _cancel_pending!(c, key, McpAbortError(), "Aborted")
            return (:error, McpAbortError())
        end
        if pending.timeout_ms > 0 && time() >= pending.deadline
            err = McpTimeoutError(pending.timeout_ms)
            _cancel_pending!(c, key, err, "Request timed out")
            return (:error, err)
        end
        sleep(0.005)
    end
end

function _remove_pending!(c::McpClient, key::String)
    return lock(c.lock) do
        pending = pop!(c.pending, key, nothing)
        pending === nothing && return nothing
        pending.progress_token === nothing ||
            delete!(c.progress_requests, canonical_id(pending.progress_token))
        return pending
    end
end

function _cancel_pending!(c::McpClient, key::String, err, reason::String)
    pending = _remove_pending!(c, key)
    pending === nothing && return nothing
    isready(pending.channel) || put!(pending.channel, (:error, err))
    if pending.cancellable && c.transport !== nothing && c.state != :closed
        try
            send!(c.transport,
                  rpc_notification("notifications/cancelled",
                                   Dict{String,Any}("requestId" => parse(Int, key), "reason" => reason)))
        catch send_err
            @debug "MCP cancel notification failed" _group=LOG_TAG exception=(send_err, catch_backtrace())
        end
    end
    return nothing
end

function _notify(c::McpClient, method::AbstractString, params=nothing; allow_connecting::Bool=false)
    transport = _require_transport(c, allow_connecting)
    send!(transport, rpc_notification(method, params))
    return nothing
end

function notify(c::McpClient, method::AbstractString, params=nothing)
    return _notify(c, method, params)
end

function _handle_message!(c::McpClient, message)
    kind = message_kind(message)
    if kind === :success || kind === :error
        _handle_response!(c, message)
    elseif kind === :request
        @async _handle_server_request!(c, message)
    elseif kind === :notification
        _handle_notification!(c, String(message["method"]), get(message, "params", nothing))
    else
        _emit_client_error(c, McpError(JSON_RPC_INVALID_REQUEST, "Received invalid JSON-RPC message"))
    end
    return nothing
end

function _handle_response!(c::McpClient, message)
    key = canonical_id(message["id"])
    pending = _remove_pending!(c, key)
    if pending === nothing
        _emit_client_error(c, ErrorException("Received response for unknown MCP request $(message["id"])"))
        return nothing
    end
    if message_kind(message) === :error
        err = message["error"]
        put!(pending.channel, (:error, McpError(Int(err["code"]), String(err["message"]),
                                                get(err, "data", nothing))))
    else
        put!(pending.channel, (:success, message["result"]))
    end
    return nothing
end

function _handle_server_request!(c::McpClient, message)
    transport = c.transport
    transport === nothing && return nothing
    method = String(message["method"])
    handler = get(c.request_handlers, method, nothing)
    if handler === nothing
        try
            send!(transport, rpc_error(message["id"], JSON_RPC_METHOD_NOT_FOUND,
                                       "Method not found: $(method)"))
        catch err
            _emit_client_error(c, err)
        end
        return nothing
    end
    try
        result = handler(get(message, "params", nothing))
        send!(transport, rpc_result(message["id"], result === nothing ? Dict{String,Any}() : result))
    catch err
        if err isa McpError
            send!(transport, rpc_error(message["id"], err.code, err.message, err.data))
        else
            send!(transport, rpc_error(message["id"], JSON_RPC_INTERNAL_ERROR,
                                       sprint(showerror, err)))
        end
    end
    return nothing
end

function _handle_notification!(c::McpClient, method::String, params)
    if method == "notifications/progress"
        _handle_progress!(c, params)
    end
    for listener in copy(get(c.notification_listeners, method, Function[]))
        try
            listener(params)
        catch err
            _emit_client_error(c, err)
        end
    end
    return nothing
end

function _handle_progress!(c::McpClient, params)
    is_object(params) || return nothing
    token = get(params, "progressToken", nothing)
    is_jsonrpc_id(token) || return nothing
    progress = get(params, "progress", nothing)
    progress isa Number || return nothing
    key = get(c.progress_requests, canonical_id(token), nothing)
    key === nothing && return nothing
    pending = get(c.pending, key, nothing)
    pending === nothing && return nothing
    pending.deadline = time() + pending.timeout_ms / 1000
    if pending.on_progress !== nothing
        try
            pending.on_progress(params)
        catch err
            _emit_client_error(c, err)
        end
    end
    return nothing
end

function ping(c::McpClient, options::McpRequestOptions=McpRequestOptions())
    request(c, "ping", nothing, options)
    return nothing
end

function _list_page(c::McpClient, method::String, key::String, cursor,
                    options::McpRequestOptions)
    params = cursor === nothing ? nothing : Dict{String,Any}("cursor" => cursor)
    result = request(c, method, params, options)
    is_object(result) || throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP $(method) result"))
    items = get(result, key, nothing)
    items isa AbstractVector ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP $(method) result"))
    for item in items
        is_object(item) ||
            throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid entry in MCP $(method) result"))
    end
    next_cursor = get(result, "nextCursor", nothing)
    if next_cursor === nothing || next_cursor == ""
        next_cursor = nothing
    elseif !(next_cursor isa AbstractString)
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP $(method) cursor"))
    end
    return (items=items, next_cursor=next_cursor)
end

function _list_all(c::McpClient, method::String, key::String,
                   is_item::Function, options::McpRequestOptions)
    items = Any[]
    seen = Set{String}()
    cursor = nothing
    for _ in 1:MAX_LIST_PAGES
        page = _list_page(c, method, key, cursor, options)
        for item in page.items
            is_item(item) || throw(McpError(JSON_RPC_INVALID_REQUEST,
                                            "Invalid entry in MCP $(method) result"))
            push!(items, item)
        end
        page.next_cursor === nothing && return items
        page.next_cursor in seen &&
            throw(ErrorException("MCP $(method) returned duplicate cursor: $(page.next_cursor)"))
        push!(seen, page.next_cursor)
        cursor = page.next_cursor
    end
    throw(ErrorException("MCP $(method) exceeded $(MAX_LIST_PAGES) pages"))
end

is_tool_item(tool) = get(tool, "name", nothing) isa AbstractString &&
                     is_object(get(tool, "inputSchema", nothing))
is_resource_item(resource) = get(resource, "uri", nothing) isa AbstractString &&
    (get(resource, "name", nothing) === nothing || get(resource, "name", nothing) isa AbstractString)
is_template_item(template) = get(template, "uriTemplate", nothing) isa AbstractString &&
    (get(template, "name", nothing) === nothing || get(template, "name", nothing) isa AbstractString)

function list_tools(c::McpClient, options::McpRequestOptions=McpRequestOptions())
    return _list_all(c, "tools/list", "tools", is_tool_item, options)
end

function list_resources(c::McpClient, options::McpRequestOptions=McpRequestOptions())
    return _list_all(c, "resources/list", "resources", is_resource_item, options)
end

function list_resources_page(c::McpClient, cursor=nothing,
                             options::McpRequestOptions=McpRequestOptions())
    page = _list_page(c, "resources/list", "resources", cursor, options)
    return (resources=page.items, next_cursor=page.next_cursor)
end

function list_resource_templates(c::McpClient, options::McpRequestOptions=McpRequestOptions())
    return _list_all(c, "resources/templates/list", "resourceTemplates", is_template_item, options)
end

function list_resource_templates_page(c::McpClient, cursor=nothing,
                                      options::McpRequestOptions=McpRequestOptions())
    page = _list_page(c, "resources/templates/list", "resourceTemplates", cursor, options)
    return (resourceTemplates=page.items, next_cursor=page.next_cursor)
end

function read_resource(c::McpClient, uri::AbstractString,
                       options::McpRequestOptions=McpRequestOptions())
    result = request(c, "resources/read", Dict{String,Any}("uri" => String(uri)), options)
    is_object(result) || throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP resources/read result"))
    contents = get(result, "contents", nothing)
    contents isa AbstractVector ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP resources/read result"))
    for content in contents
        is_object(content) && get(content, "uri", nothing) isa AbstractString &&
            (get(content, "text", nothing) isa AbstractString ||
             get(content, "blob", nothing) isa AbstractString) ||
            throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid contents in MCP resources/read result"))
    end
    return result
end

function list_prompts(c::McpClient, options::McpRequestOptions=McpRequestOptions())
    return _list_all(c, "prompts/list", "prompts",
                     p -> get(p, "name", nothing) isa AbstractString, options)
end

function get_prompt(c::McpClient, name::AbstractString; arguments=nothing,
                    options::McpRequestOptions=McpRequestOptions())
    params = Dict{String,Any}("name" => String(name))
    arguments === nothing || (params["arguments"] = arguments)
    return request(c, "prompts/get", params, options)
end

function call_tool(c::McpClient, name::AbstractString; arguments=nothing,
                   options::McpRequestOptions=McpRequestOptions())
    params = Dict{String,Any}("name" => String(name))
    arguments === nothing || (params["arguments"] = arguments)
    result = request(c, "tools/call", params, options)
    is_object(result) || throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP tools/call result"))
    content = get(result, "content", nothing)
    content === nothing && (result["content"] = Any[])
    result["content"] isa AbstractVector ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP tools/call result"))
    return result
end

function close!(c::McpClient)
    transport = c.transport
    c.transport = nothing
    for dispose in c.disposers
        try
            dispose()
        catch err
            @debug "disposing MCP transport listener failed" _group=LOG_TAG exception=(err, catch_backtrace())
        end
    end
    empty!(c.disposers)
    _mark_closed!(c, McpConnectionClosedError())
    transport === nothing || close!(transport)
    return nothing
end

Base.close(c::McpClient) = close!(c)
