const LOG_TAG = "mcp_errors"

"""JSON-RPC or MCP protocol error. `data` is preserved verbatim."""
struct McpError <: Exception
    code::Int
    message::String
    data::Any
end
McpError(code::Integer, message::AbstractString) = McpError(Int(code), String(message), nothing)

function Base.showerror(io::IO, err::McpError)
    print(io, "MCP error $(err.code): ", err.message)
    err.data === nothing || print(io, " (", err.data, ")")
    return nothing
end

"""The transport or client is closed."""
struct McpConnectionClosedError <: Exception
    message::String
end
McpConnectionClosedError() = McpConnectionClosedError("MCP connection closed")

Base.showerror(io::IO, err::McpConnectionClosedError) = print(io, err.message)

"""A request exceeded its timeout."""
struct McpTimeoutError <: Exception
    timeout_ms::Int
end

Base.showerror(io::IO, err::McpTimeoutError) =
    print(io, "MCP request timed out after ", err.timeout_ms, "ms")

"""The caller aborted a request."""
struct McpAbortError <: Exception
    message::String
end
McpAbortError() = McpAbortError("MCP request aborted")

Base.showerror(io::IO, err::McpAbortError) = print(io, err.message)

const JSON_RPC_PARSE_ERROR = -32700
const JSON_RPC_INVALID_REQUEST = -32600
const JSON_RPC_METHOD_NOT_FOUND = -32601
const JSON_RPC_INVALID_PARAMS = -32602
const JSON_RPC_INTERNAL_ERROR = -32603
