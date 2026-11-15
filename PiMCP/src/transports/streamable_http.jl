const LOG_TAG = "mcp_http"

mutable struct StreamableHttpTransport <: AbstractTransport
    url::String
    headers::Dict{String,String}
    auth_provider::Any
    events::TransportEvents
    session_id::Union{Nothing,String}
    protocol_version::Union{Nothing,String}
    last_event_id::Union{Nothing,String}
    request_timeout::Int
    read_timeout::Int
    close_timeout_ms::Int
    get_stream::Bool
    started::Bool
    closed::Bool
    stop::Channel{Nothing}
    get_task::Union{Nothing,Task}
    active_stream::Any
    lock::ReentrantLock
end

"""
    StreamableHttpTransport(; url, headers=Dict(), auth_provider=nothing,
                            request_timeout=30, read_timeout=0,
                            close_timeout_ms=2000)

MCP Streamable HTTP transport. POSTs JSON-RPC messages, tracks
`Mcp-Session-Id`, consumes JSON or SSE responses, and maintains the server's
GET stream with `Last-Event-ID` reconnection. `auth_provider` must implement
`current_headers` and optionally `refresh_auth!`.
"""
function StreamableHttpTransport(; url::AbstractString, headers=Dict{String,String}(),
                                 auth_provider=nothing, request_timeout::Real=30,
                                 read_timeout::Real=0,
                                 close_timeout_ms::Integer=2000, get_stream::Bool=true)
    return StreamableHttpTransport(String(url),
        Dict{String,String}(String(k) => String(v) for (k, v) in headers),
        auth_provider, TransportEvents(), nothing, nothing, nothing,
        Int(request_timeout), Int(read_timeout), Int(close_timeout_ms), get_stream,
        false, false, Channel{Nothing}(1), nothing, nothing, ReentrantLock())
end

function _http_headers(t::StreamableHttpTransport; include_protocol::Bool=true,
                       accept::AbstractString="application/json, text/event-stream")
    headers = copy(t.headers)
    haskey(headers, "Accept") || (headers["Accept"] = accept)
    t.session_id === nothing || (headers["Mcp-Session-Id"] = t.session_id)
    if include_protocol && t.protocol_version !== nothing
        headers["MCP-Protocol-Version"] = t.protocol_version
    end
    if t.auth_provider !== nothing
        merge!(headers, current_headers(t.auth_provider))
    end
    return headers
end

function _record_session!(t::StreamableHttpTransport, response)
    session = HTTP.header(response, "Mcp-Session-Id")
    isempty(session) || (t.session_id = session)
    return nothing
end

function _parse_sse_text!(t::StreamableHttpTransport, text::AbstractString)
    event_id = nothing
    data = String[]
    for raw in split(text, '\n')
        line = endswith(raw, '\r') ? raw[1:prevind(raw, lastindex(raw))] : raw
        if isempty(line)
            if !isempty(data)
                payload = join(data, "\n")
                try
                    emit_message!(t, parse_rpc_json(payload))
                catch err
                    emit_error!(t, err)
                end
            end
            event_id = nothing
            empty!(data)
        elseif startswith(line, "id:")
            event_id = strip(line[4:end])
            t.last_event_id = event_id
        elseif startswith(line, "data:")
            push!(data, startswith(line, "data: ") ? line[7:end] : strip(line[6:end]))
        end
    end
    if !isempty(data)
        try
            emit_message!(t, parse_rpc_json(join(data, "\n")))
        catch err
            emit_error!(t, err)
        end
    end
    return nothing
end

function _consume_response!(t::StreamableHttpTransport, response)
    _record_session!(t, response)
    status = Int(response.status)
    status == 202 && return nothing
    content_type = lowercase(HTTP.header(response, "Content-Type"))
    text = String(response.body)
    if occursin("text/event-stream", content_type)
        _parse_sse_text!(t, text)
    elseif !isempty(strip(text))
        try
            emit_message!(t, parse_rpc_json(text))
        catch err
            emit_error!(t, err)
        end
    end
    return nothing
end

function _send_post!(t::StreamableHttpTransport, message)
    headers = _http_headers(t)
    response = HTTP.request("POST", t.url; headers=headers, body=JSON.json(message),
                            readtimeout=t.request_timeout, connect_timeout=t.request_timeout,
                            retry=false, status_exception=false)
    if Int(response.status) == 401 && t.auth_provider !== nothing
        refresh_auth!(t.auth_provider) || throw(auth_required_error(t.auth_provider))
        headers = _http_headers(t)
        response = HTTP.request("POST", t.url; headers=headers, body=JSON.json(message),
                                readtimeout=t.request_timeout, connect_timeout=t.request_timeout,
                                retry=false, status_exception=false)
    end
    if Int(response.status) == 401
        throw(auth_required_error(t.auth_provider === nothing ? StaticAuthProvider() : t.auth_provider))
    end
    if Int(response.status) < 200 || Int(response.status) >= 300
        throw(McpError(Int(response.status), "MCP HTTP request failed",
                       isempty(String(response.body)) ? nothing : String(response.body)))
    end
    _consume_response!(t, response)
    return nothing
end

function start!(t::StreamableHttpTransport)
    lock(t.lock) do
        t.started && throw(ArgumentError("MCP HTTP transport already started"))
        t.closed && throw(McpConnectionClosedError())
        t.started = true
    end
    t.get_stream && (t.get_task = @async _get_loop(t))
    return t
end

function send!(t::StreamableHttpTransport, message; options::SendOptions=SendOptions())
    t.closed && throw(McpConnectionClosedError())
    signal_aborted(options.signal) && throw(McpAbortError())
    try
        _send_post!(t, message)
    catch err
        throw(err isa McpError || err isa OAuthRequiredError ? err :
              McpConnectionClosedError("MCP HTTP request failed: $(sprint(showerror, err))"))
    end
    return nothing
end

function _get_loop(t::StreamableHttpTransport)
    while !t.closed && !isready(t.stop)
        headers = try
            _http_headers(t)
        catch err
            emit_error!(t, err)
            sleep(0.2)
            continue
        end
        t.last_event_id === nothing || (headers["Last-Event-ID"] = t.last_event_id)
        try
            HTTP.open("GET", t.url; headers=headers, readtimeout=t.read_timeout) do stream
                t.active_stream = stream
                event_id = nothing
                data = String[]
                while !t.closed && !isready(t.stop) && !eof(stream)
                    raw = readline(stream)
                    line = endswith(raw, '\r') ? raw[1:prevind(raw, lastindex(raw))] : raw
                    if isempty(line)
                        if !isempty(data)
                            try
                                emit_message!(t, parse_rpc_json(join(data, "\n")))
                            catch err
                                emit_error!(t, err)
                            end
                        end
                        event_id = nothing
                        empty!(data)
                    elseif startswith(line, "id:")
                        event_id = strip(line[4:end])
                        t.last_event_id = event_id
                    elseif startswith(line, "data:")
                        push!(data, startswith(line, "data: ") ? line[7:end] : strip(line[6:end]))
                    end
                end
            end
        catch err
            t.closed || isready(t.stop) || @debug "MCP HTTP GET stream ended" _group=LOG_TAG exception=(err, catch_backtrace())
        finally
            t.active_stream = nothing
        end
        t.closed || isready(t.stop) || sleep(0.2)
    end
    return nothing
end

function close!(t::StreamableHttpTransport)
    lock(t.lock) do
        t.closed && return nothing
        t.closed = true
    end
    isready(t.stop) || put!(t.stop, nothing)
    if t.active_stream !== nothing
        try close(t.active_stream) catch err
            @debug "closing MCP HTTP stream failed" _group=LOG_TAG exception=(err, catch_backtrace())
        end
    end
    t.get_task === nothing || try wait(t.get_task) catch end
    emit_close!(t)
    return nothing
end

Base.close(t::StreamableHttpTransport) = close!(t)
