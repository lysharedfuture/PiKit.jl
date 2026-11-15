const LOG_TAG = "mcp_stdio"

const STDIN_CLOSE_GRACE_SECONDS = 0.5
const DEFAULT_CLOSE_TIMEOUT_MS = 2000

mutable struct StdioTransport <: AbstractTransport
    command::String
    args::Vector{String}
    cwd::Union{Nothing,String}
    env::Dict{String,String}
    inherit_env::Bool
    stderr_mode::Symbol
    stderr_callback::Any
    max_message_bytes::Int
    max_stderr_bytes::Int
    close_timeout_ms::Int
    events::TransportEvents
    process::Union{Nothing,Base.Process}
    stdin::Union{Nothing,IO}
    stdout::Union{Nothing,IO}
    stderr::Union{Nothing,IO}
    stdout_task::Union{Nothing,Task}
    stderr_task::Union{Nothing,Task}
    stderr_tail::StderrTail
    started::Bool
    closed::Bool
    lock::ReentrantLock
end

"""
    StdioTransport(; command, args=String[], cwd=nothing, env=Dict(),
                     inherit_env=true, stderr=:pipe, on_stderr=nothing,
                     max_message_bytes=DEFAULT_MAX_MESSAGE_BYTES,
                     max_stderr_bytes=DEFAULT_MAX_STDERR_BYTES,
                     close_timeout_ms=DEFAULT_CLOSE_TIMEOUT_MS)

Newline-delimited JSON-RPC over a child process's stdin/stdout. `stderr`
is `:pipe` (bounded tail plus `on_stderr`) or `:inherit`.
"""
function StdioTransport(; command::AbstractString, args=String[], cwd=nothing,
                        env::AbstractDict=Dict{String,String}(), inherit_env::Bool=true,
                        stderr::Symbol=:pipe, on_stderr=nothing,
                        max_message_bytes::Integer=DEFAULT_MAX_MESSAGE_BYTES,
                        max_stderr_bytes::Integer=DEFAULT_MAX_STDERR_BYTES,
                        close_timeout_ms::Integer=DEFAULT_CLOSE_TIMEOUT_MS)
    stderr in (:pipe, :inherit) || throw(ArgumentError("stderr must be :pipe or :inherit"))
    return StdioTransport(String(command), String[String(a) for a in args],
                          cwd === nothing ? nothing : String(cwd),
                          Dict{String,String}(String(k) => String(v) for (k, v) in env),
                          inherit_env, stderr, on_stderr, Int(max_message_bytes),
                          Int(max_stderr_bytes), Int(close_timeout_ms), TransportEvents(),
                          nothing, nothing, nothing, nothing, nothing, nothing,
                          StderrTail(Int(max_stderr_bytes)), false, false, ReentrantLock())
end

getpid_field(t::StdioTransport) = t.process === nothing ? nothing : process_pid(t.process)

"""Last bytes written to stderr (bounded)."""
stderr_text(t::StdioTransport) = t.stderr_tail.text

function start!(t::StdioTransport)
    lock(t.lock) do
        t.started && throw(ArgumentError("MCP stdio transport already started"))
        t.closed && throw(McpConnectionClosedError())
        t.started = true
    end
    cmd = Cmd(vcat([t.command], t.args))
    t.cwd === nothing || (cmd = Cmd(cmd; dir=t.cwd))
    if t.inherit_env
        t.env == Dict{String,String}() || (cmd = setenv(cmd, merge(ENV, t.env)))
    else
        cmd = setenv(cmd, t.env)
    end
    input = Pipe()
    output = Pipe()
    errors = t.stderr_mode == :pipe ? Pipe() : nothing
    process = errors === nothing ?
        run(pipeline(cmd, stdin=input, stdout=output); wait=false) :
        run(pipeline(cmd, stdin=input, stdout=output, stderr=errors); wait=false)
    t.process = process
    t.stdin = input.in
    t.stdout = output.out
    t.stderr = errors === nothing ? nothing : errors.out
    t.stdout_task = @async _read_stdout_loop(t, t.stdout, t.max_message_bytes)
    t.stderr_task = errors === nothing ? nothing :
        @async _read_stderr_loop(t.stderr_tail, t.stderr, t.stderr_callback)
    @debug "started MCP stdio server" _group=LOG_TAG command=t.command pid=getpid_field(t)
    return t
end

function send!(t::StdioTransport, message; options::SendOptions=SendOptions())
    t.closed && throw(McpConnectionClosedError())
    signal_aborted(options.signal) && throw(McpAbortError())
    t.stdin === nothing && throw(McpConnectionClosedError())
    try
        write(t.stdin, JSON.json(message), '\n')
        flush(t.stdin)
    catch err
        throw(McpConnectionClosedError("MCP stdio transport is closed: $(sprint(showerror, err))"))
    end
    return nothing
end

function _wait_exit(process::Base.Process, seconds::Float64)
    seconds <= 0 && return process.exitcode !== nothing
    return timedwait(() -> process.exitcode !== nothing, seconds; pollint=0.01) === :ok
end

function close!(t::StdioTransport)
    lock(t.lock) do
        t.closed && return nothing
        t.closed = true
    end
    process = t.process
    if process === nothing
        emit_close!(t)
        return nothing
    end
    try
        t.stdin === nothing || close(t.stdin)
    catch err
        @debug "closing MCP stdin failed" _group=LOG_TAG exception=(err, catch_backtrace())
    end
    grace = min(STDIN_CLOSE_GRACE_SECONDS, t.close_timeout_ms / 1000)
    if !_wait_exit(process, grace)
        kill_process_tree(process, Base.SIGTERM)
        if !_wait_exit(process, t.close_timeout_ms / 1000)
            kill_process_tree(process, Base.SIGKILL)
            _wait_exit(process, 1.0)
        end
    end
    # Children may hold the pipes open after the direct child exited.
    kill_process_tree(process, Base.SIGTERM)
    for io in (t.stdin, t.stdout, t.stderr)
        io === nothing && continue
        try
            close(io)
        catch err
            @debug "closing MCP stdio pipe failed" _group=LOG_TAG exception=(err, catch_backtrace())
        end
    end
    emit_close!(t)
    @debug "closed MCP stdio server" _group=LOG_TAG pid=process_pid(process)
    return nothing
end

Base.close(t::StdioTransport) = close!(t)
