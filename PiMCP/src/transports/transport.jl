const LOG_TAG = "mcp_transport"

const DEFAULT_MAX_MESSAGE_BYTES = 16 * 1024 * 1024
const DEFAULT_MAX_STDERR_BYTES = 64 * 1024

"""Send options; `signal` may expose `is_aborted(signal)` or `aborted`."""
struct SendOptions
    signal::Any
end
SendOptions(; signal=nothing) = SendOptions(signal)

function signal_aborted(signal)
    signal === nothing && return false
    if signal isa Base.Event
        return isready(signal)
    end
    if hasproperty(signal, :aborted)
        return Bool(getproperty(signal, :aborted))
    end
    if hasproperty(signal, :flag)
        return Bool(getproperty(signal, :flag))
    end
    try
        return Bool(Base.invokelatest(is_aborted, signal))
    catch err
        err isa MethodError || rethrow()
        return false
    end
end

abstract type AbstractTransport end

mutable struct TransportEvents
    message_listeners::Vector{Function}
    error_listeners::Vector{Function}
    close_listeners::Vector{Function}
    closed::Bool
    lock::ReentrantLock
end
TransportEvents() = TransportEvents(Function[], Function[], Function[], false, ReentrantLock())

events(t::AbstractTransport) = getfield(t, :events)

function on_message(t::AbstractTransport, f::Function)
    ev = events(t)
    lock(ev.lock) do
        push!(ev.message_listeners, f)
    end
    return () -> lock(ev.lock) do
        idx = findfirst(x -> x === f, ev.message_listeners)
        idx === nothing || deleteat!(ev.message_listeners, idx)
    end
end

function on_error(t::AbstractTransport, f::Function)
    ev = events(t)
    lock(ev.lock) do
        push!(ev.error_listeners, f)
    end
    return () -> lock(ev.lock) do
        idx = findfirst(x -> x === f, ev.error_listeners)
        idx === nothing || deleteat!(ev.error_listeners, idx)
    end
end

function on_close(t::AbstractTransport, f::Function)
    ev = events(t)
    lock(ev.lock) do
        push!(ev.close_listeners, f)
    end
    return () -> lock(ev.lock) do
        idx = findfirst(x -> x === f, ev.close_listeners)
        idx === nothing || deleteat!(ev.close_listeners, idx)
    end
end

function emit_message!(t::AbstractTransport, message)
    ev = events(t)
    listeners = lock(ev.lock) do
        copy(ev.message_listeners)
    end
    for listener in listeners
        try
            listener(message)
        catch err
            @error "MCP message listener failed" _group=LOG_TAG exception=(err, catch_backtrace())
            emit_error!(t, err)
        end
    end
    return nothing
end

function emit_error!(t::AbstractTransport, err)
    ev = events(t)
    listeners = lock(ev.lock) do
        copy(ev.error_listeners)
    end
    for listener in listeners
        try
            listener(err)
        catch listener_err
            @error "MCP error listener failed" _group=LOG_TAG exception=(listener_err, catch_backtrace())
        end
    end
    return nothing
end

function emit_close!(t::AbstractTransport)
    ev = events(t)
    listeners = lock(ev.lock) do
        ev.closed && return Function[]
        ev.closed = true
        copy(ev.close_listeners)
    end
    for listener in listeners
        try
            listener()
        catch err
            @error "MCP close listener failed" _group=LOG_TAG exception=(err, catch_backtrace())
        end
    end
    return nothing
end

function _read_stdout_loop(t::AbstractTransport, io::IO, max_message_bytes::Int)
    try
        while !eof(io)
            line = readline(io; keep=false)
            line = endswith(line, "\r") ? line[1:prevind(line, lastindex(line))] : line
            isempty(strip(line)) && continue
            if sizeof(line) > max_message_bytes
                emit_error!(t, ErrorException("MCP message exceeds $(max_message_bytes) bytes"))
                continue
            end
            message = try
                parse_rpc_json(line)
            catch err
                emit_error!(t, err)
                continue
            end
            emit_message!(t, message)
        end
    catch err
        isopen(io) || eof(io) || emit_error!(t, err)
    finally
        emit_close!(t)
    end
    return nothing
end

mutable struct StderrTail
    text::String
    max_bytes::Int
end
StderrTail(max_bytes::Int=DEFAULT_MAX_STDERR_BYTES) = StderrTail("", max_bytes)

function _read_stderr_loop(tail::StderrTail, io::IO, callback)
    try
        while !eof(io)
            chunk = readavailable(io)
            isempty(chunk) && continue
            text = String(chunk)
            callback === nothing || callback(text)
            tail.text *= text
            if sizeof(tail.text) > tail.max_bytes
                tail.text = String(codeunits(tail.text)[end - tail.max_bytes + 1:end])
            end
        end
    catch err
        isopen(io) || eof(io) || @debug "MCP stderr reader stopped" _group=LOG_TAG exception=(err, catch_backtrace())
    end
    return nothing
end

process_pid(process::Base.Process) = getpid(process)

function kill_process_tree(process::Base.Process, sig)
    pid = process_pid(process)
    if !Sys.iswindows()
        rc = ccall(:kill, Cint, (Cint, Cint), -pid, Int(sig))
        rc == 0 && return true
    end
    try
        kill(process, sig)
        return true
    catch err
        @debug "MCP process kill failed" _group=LOG_TAG pid=pid exception=(err, catch_backtrace())
        return false
    end
end
