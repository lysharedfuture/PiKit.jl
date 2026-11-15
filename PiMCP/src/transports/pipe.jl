const LOG_TAG = "mcp_pipe"

mutable struct PipeTransport <: AbstractTransport
    input::IO
    output::IO
    process::Union{Nothing,Base.Process}
    close_timeout_ms::Int
    on_close::Any
    max_message_bytes::Int
    events::TransportEvents
    stdout_task::Union{Nothing,Task}
    started::Bool
    closed::Bool
    lock::ReentrantLock
end

"""
    PipeTransport(input, output; process=nothing, on_close=nothing,
                  max_message_bytes=DEFAULT_MAX_MESSAGE_BYTES,
                  close_timeout_ms=DEFAULT_CLOSE_TIMEOUT_MS)

Reuse MCP stdio framing on streams of a program started elsewhere. `input` is
written to, `output` is read from. `on_close` runs before streams are closed;
`process`, when given, is terminated with SIGTERM/SIGKILL escalation.
"""
function PipeTransport(input::IO, output::IO; process=nothing, on_close=nothing,
                       max_message_bytes::Integer=DEFAULT_MAX_MESSAGE_BYTES,
                       close_timeout_ms::Integer=DEFAULT_CLOSE_TIMEOUT_MS)
    return PipeTransport(input, output, process, Int(close_timeout_ms), on_close,
                         Int(max_message_bytes), TransportEvents(), nothing, false, false,
                         ReentrantLock())
end

function start!(t::PipeTransport)
    lock(t.lock) do
        t.started && throw(ArgumentError("MCP pipe transport already started"))
        t.closed && throw(McpConnectionClosedError())
        t.started = true
    end
    t.stdout_task = @async _read_stdout_loop(t, t.output, t.max_message_bytes)
    return t
end

function send!(t::PipeTransport, message; options::SendOptions=SendOptions())
    t.closed && throw(McpConnectionClosedError())
    signal_aborted(options.signal) && throw(McpAbortError())
    try
        write(t.input, JSON.json(message), '\n')
        flush(t.input)
    catch err
        throw(McpConnectionClosedError("MCP pipe transport is closed: $(sprint(showerror, err))"))
    end
    return nothing
end

function close!(t::PipeTransport)
    lock(t.lock) do
        t.closed && return nothing
        t.closed = true
    end
    t.on_close === nothing || try
        t.on_close()
    catch err
        @warn "MCP pipe close callback failed" _group=LOG_TAG exception=(err, catch_backtrace())
    end
    if t.process !== nothing
        process = t.process
        if !_wait_exit(process, min(STDIN_CLOSE_GRACE_SECONDS, t.close_timeout_ms / 1000))
            kill_process_tree(process, Base.SIGTERM)
            if !_wait_exit(process, t.close_timeout_ms / 1000)
                kill_process_tree(process, Base.SIGKILL)
                _wait_exit(process, 1.0)
            end
        end
    end
    for io in (t.input, t.output)
        try
            close(io)
        catch err
            @debug "closing MCP pipe failed" _group=LOG_TAG exception=(err, catch_backtrace())
        end
    end
    emit_close!(t)
    return nothing
end

Base.close(t::PipeTransport) = close!(t)
