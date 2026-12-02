const LOG_TAG = "mcp_naming"

const MAX_TOOL_NAME_LENGTH = 64

"""
    create_mcp_tool_name(server, tool; is_taken=name -> false) -> String

`mcp__<server>__<tool>` with everything but `[A-Za-z0-9_]` replaced by `_`.
Names longer than 64 characters, or already taken, get a stable SHA-256 suffix.
"""
function create_mcp_tool_name(server::AbstractString, tool::AbstractString;
                              is_taken::Function = _ -> false)
    name = replace("mcp__$(server)__$(tool)", r"[^A-Za-z0-9_]" => "_")
    if length(name) <= MAX_TOOL_NAME_LENGTH && !is_taken(name)
        return name
    end
    hash = first(bytes2hex(sha256("$(server)\0$(tool)")), 8)
    return "$(first(name, MAX_TOOL_NAME_LENGTH - length(hash) - 1))_$(hash)"
end

"""Namespace of a server's tools: `mcp__<server>` with `-` replaced by `_`."""
mcp_namespace(server::AbstractString) = "mcp__" * replace(server, "-" => "_")

"""
    normalize_mcp_input_schema(schema) -> Dict{String,Any}

Normalize an MCP tool input schema to an object schema: fill `type="object"`
and an empty `properties` when missing; keep other keywords.
"""
function normalize_mcp_input_schema(schema)
    out = schema isa AbstractDict ? Dict{String,Any}(String(k) => v for (k, v) in schema) :
                                   Dict{String,Any}()
    haskey(out, "type") || (out["type"] = "object")
    haskey(out, "properties") || (out["properties"] = Dict{String,Any}())
    return out
end

"""One-line server summary: configured description's first line, else initialize instructions' first line."""
function mcp_server_summary(description, instructions)
    text = description isa AbstractString && !isempty(strip(description)) ? description :
           (instructions isa AbstractString ? instructions : "")
    return strip(first(split(text, '\n')))
end
