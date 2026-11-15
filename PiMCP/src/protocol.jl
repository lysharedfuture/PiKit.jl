const LOG_TAG = "mcp_protocol"

const LATEST_PROTOCOL_VERSION = "2025-11-25"
const SUPPORTED_PROTOCOL_VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")

is_object(x) = x isa AbstractDict
is_jsonrpc_id(x) = x isa Integer || x isa AbstractString

canonical_id(x) = x isa Integer ? string(Int(x)) : string(x)

function json_object(x)
    x isa AbstractDict || return nothing
    return Dict{String,Any}(String(k) => v for (k, v) in x)
end

function rpc_request(id, method::AbstractString, params=nothing)
    message = Dict{String,Any}("jsonrpc" => "2.0", "id" => id, "method" => String(method))
    params === nothing || (message["params"] = params)
    return message
end

function rpc_notification(method::AbstractString, params=nothing)
    message = Dict{String,Any}("jsonrpc" => "2.0", "method" => String(method))
    params === nothing || (message["params"] = params)
    return message
end

function rpc_result(id, result)
    return Dict{String,Any}("jsonrpc" => "2.0", "id" => id, "result" => result)
end

function rpc_error(id, code::Integer, message::AbstractString, data=nothing)
    err = Dict{String,Any}("code" => Int(code), "message" => String(message))
    data === nothing || (err["data"] = data)
    return Dict{String,Any}("jsonrpc" => "2.0", "id" => id, "error" => err)
end

"""`:request`, `:notification`, `:success`, or `:error`; `nothing` when invalid."""
function message_kind(message)
    is_object(message) || return nothing
    get(message, "jsonrpc", nothing) == "2.0" || return nothing
    if haskey(message, "method") && message["method"] isa AbstractString
        return haskey(message, "id") && is_jsonrpc_id(message["id"]) ? :request : :notification
    end
    haskey(message, "id") && is_jsonrpc_id(message["id"]) || return nothing
    if haskey(message, "result") && !haskey(message, "error")
        return :success
    end
    if haskey(message, "error") && is_object(message["error"])
        err = message["error"]
        return get(err, "code", nothing) isa Number && get(err, "message", nothing) isa AbstractString ? :error : nothing
    end
    return nothing
end

"""Validate and return a parsed JSON-RPC message."""
function parse_rpc_message(value)
    message_kind(value) === nothing &&
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid JSON-RPC message"))
    return value
end

function parse_rpc_json(text::AbstractString)
    try
        return parse_rpc_message(JSON.parse(text))
    catch err
        err isa McpError && rethrow()
        throw(McpError(JSON_RPC_PARSE_ERROR, "Invalid JSON: $(sprint(showerror, err))"))
    end
end

function init_params(; protocol_version=LATEST_PROTOCOL_VERSION, capabilities=Dict{String,Any}(),
                     name::AbstractString="pikit", version::AbstractString="0.2.0", title=nothing)
    client_info = Dict{String,Any}("name" => String(name), "version" => String(version))
    title === nothing || (client_info["title"] = String(title))
    return Dict{String,Any}(
        "protocolVersion" => String(protocol_version),
        "capabilities" => capabilities,
        "clientInfo" => client_info,
    )
end

function validate_initialize_result(result)
    is_object(result) || throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP initialize result"))
    get(result, "protocolVersion", nothing) isa AbstractString ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP initialize result"))
    is_object(get(result, "capabilities", nothing)) ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP initialize result"))
    info = get(result, "serverInfo", nothing)
    (is_object(info) && get(info, "name", nothing) isa AbstractString &&
        get(info, "version", nothing) isa AbstractString) ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP initialize result"))
    instr = get(result, "instructions", nothing)
    instr === nothing || instr isa AbstractString ||
        throw(McpError(JSON_RPC_INVALID_REQUEST, "Invalid MCP initialize result"))
    return result
end
