const LOG_TAG = "mcp_content"

struct McpTextContent
    text::String
end

struct McpImageContent
    data::String
    mime_type::String
end

_content_text(text) = McpTextContent(String(text))

function _resource_to_llm(resource)
    is_object(resource) || return _content_text("[invalid MCP resource]")
    text = get(resource, "text", nothing)
    text isa AbstractString && return _content_text(text)
    blob = get(resource, "blob", nothing)
    mime = get(resource, "mimeType", nothing)
    uri = get(resource, "uri", "")
    if blob isa AbstractString && mime isa AbstractString && startswith(mime, "image/")
        return McpImageContent(String(blob), String(mime))
    end
    return _content_text("[binary resource $(uri) ($(mime === nothing ? "unknown type" : mime)) omitted]")
end

function _block_to_llm(block)
    is_object(block) || return _content_text("[invalid MCP content block]")
    typ = get(block, "type", nothing)
    if typ == "text"
        text = get(block, "text", nothing)
        return _content_text(text isa AbstractString ? text : "")
    elseif typ == "image"
        data = get(block, "data", "")
        mime = get(block, "mimeType", "image/png")
        return McpImageContent(String(data), String(mime))
    elseif typ == "audio"
        mime = get(block, "mimeType", "unknown")
        return _content_text("[audio $(mime) omitted]")
    elseif typ == "resource_link"
        name = get(block, "name", "resource")
        uri = get(block, "uri", "")
        return _content_text("$(name): $(uri)")
    elseif typ == "resource"
        return _resource_to_llm(get(block, "resource", nothing))
    end
    return _content_text("[unsupported MCP content $(something(typ, "unknown"))]")
end

"""
    to_llm_content(result) -> Vector

Convert a `tools/call` result to model-facing text and image blocks. Text and
images pass through, embedded text resources become text, embedded image
resources become images, and audio/resource links/binary resources become
short placeholders. A result with no content but `structuredContent` becomes
its JSON text.
"""
function to_llm_content(result)
    is_object(result) || return Any[_content_text("[invalid MCP tool result]")]
    content = get(result, "content", nothing)
    blocks = content isa AbstractVector ? [_block_to_llm(b) for b in content] : Any[]
    if isempty(blocks) && haskey(result, "structuredContent")
        blocks = Any[_content_text(JSON.json(result["structuredContent"]))]
    end
    return blocks
end

const MCP_OUTPUT_MAX_BYTES = 20 * 1024
const McpOutputSaver = Function

function _truncate_middle(text::String, max_bytes::Int)
    bytes = Vector{UInt8}(codeunits(text))
    length(bytes) <= max_bytes && return nothing
    head_end = div(max_bytes, 2)
    while head_end > 0 && (bytes[head_end + 1] & 0xc0) == 0x80
        head_end -= 1
    end
    tail_start = length(bytes) - (max_bytes - div(max_bytes, 2)) + 1
    while tail_start <= length(bytes) && (bytes[tail_start] & 0xc0) == 0x80
        tail_start += 1
    end
    head = String(bytes[1:head_end])
    tail = String(bytes[tail_start:end])
    removed = length(String(bytes[head_end + 1:tail_start - 1]))
    total_lines = count(==('\n'), text) + (endswith(text, '\n') ? 0 : 1)
    return (content="$(head)…$(removed) chars truncated…$(tail)",
            total_bytes=length(bytes), total_lines=total_lines)
end

"""
    limit_mcp_content(content; save_output=nothing) -> (content, full_output_path)

Keep model-facing text within `MCP_OUTPUT_MAX_BYTES`. Longer text is cut in
the middle; when `save_output(data, ".txt")` is given, the full text is saved
and the result includes its path. Images are preserved.
"""
function limit_mcp_content(content::AbstractVector; save_output=nothing)
    text = join((c.text for c in content if c isa McpTextContent), "\n")
    truncation = _truncate_middle(text, MCP_OUTPUT_MAX_BYTES)
    truncation === nothing && return (content=content, full_output_path=nothing)
    full_path = nothing
    where = ""
    if save_output !== nothing
        try
            full_path = save_output(text, ".txt")
            where = "\n\n[Full output: $(full_path) (read it with offset/limit)]"
        catch err
            where = "\n\n[Could not save the full output: $(sprint(showerror, err))]"
        end
    end
    tokens = cld(truncation.total_bytes, 4)
    warning = "Warning: truncated output (original token count: $(tokens))\n" *
              "Total output lines: $(truncation.total_lines)\n\n" *
              truncation.content * where
    images = Any[c for c in content if c isa McpImageContent]
    return (content=Any[McpTextContent(warning); images], full_output_path=full_path)
end

# ---------------------------------------------------------------------------
# 1.6.1 model-facing content and result schema helpers

"""
    McpModelContentOptions(; save_output=nothing, read_resource_tool=nothing)

Options for [`to_mcp_model_content`](@ref): save non-text binary resources and
name the tool that reads MCP resources.
"""
struct McpModelContentOptions
    save_output::Union{Nothing,Function}
    read_resource_tool::Union{Nothing,String}
end
McpModelContentOptions(; save_output=nothing, read_resource_tool=nothing) =
    McpModelContentOptions(save_output, read_resource_tool === nothing ? nothing : String(read_resource_tool))

function _mcp_format_size(bytes::Integer)
    bytes < 1024 && return string(bytes, "B")
    bytes < 1024 * 1024 && return string(round(bytes / 1024; digits=1), "KB")
    return string(round(bytes / (1024 * 1024); digits=1), "MB")
end

function _mcp_text_mime(mime)
    mime isa AbstractString || return false
    type = lowercase(first(split(mime, ';')))
    return startswith(type, "text/") || type == "application/json" ||
           endswith(type, "+json") || endswith(type, "+xml")
end

function _mcp_extension(uri::AbstractString)
    path = try
        u = HTTP.URI(uri)
        u.path
    catch
        String(uri)
    end
    m = match(r"\.[A-Za-z0-9]{1,8}$", path)
    return m === nothing ? ".bin" : m.match
end

function _mcp_resource_content(server::AbstractString, resource, options::McpModelContentOptions)
    is_object(resource) || return Any[McpTextContent("[invalid MCP resource]")]
    text = get(resource, "text", nothing)
    text isa AbstractString && return Any[McpTextContent(text)]
    blob = get(resource, "blob", nothing)
    mime = get(resource, "mimeType", nothing)
    uri = get(resource, "uri", "")
    if blob isa AbstractString && mime isa AbstractString && startswith(mime, "image/")
        return Any[McpImageContent(String(blob), String(mime))]
    end
    if blob isa AbstractString
        data = base64decode(blob)
        if _mcp_text_mime(mime)
            return Any[McpTextContent(String(data))]
        end
        kind = string(mime === nothing ? "unknown type" : mime, ", ", _mcp_format_size(sizeof(data)))
        if options.save_output === nothing
            return Any[McpTextContent("[Binary resource $(uri) ($(kind)) omitted]")]
        end
        try
            path = options.save_output(data, _mcp_extension(uri))
            return Any[McpTextContent("[Binary resource $(uri) ($(kind)) saved to $(path)]")]
        catch err
            return Any[McpTextContent("[Binary resource $(uri) ($(kind)) could not be saved: $(sprint(showerror, err))]")]
        end
    end
    return Any[McpTextContent("[binary resource $(uri) ($(mime === nothing ? "unknown type" : mime)) omitted]")]
end

function _mcp_block_content(server::AbstractString, block, options::McpModelContentOptions)
    is_object(block) || return Any[McpTextContent("[invalid MCP content block]")]
    typ = get(block, "type", nothing)
    if typ == "resource_link"
        title = get(block, "title", nothing)
        title === nothing && (title = get(block, "name", "resource"))
        details = String[]
        mime = get(block, "mimeType", nothing)
        mime isa AbstractString && push!(details, mime)
        size = get(block, "size", nothing)
        size isa Integer && push!(details, _mcp_format_size(size))
        description = get(block, "description", nothing)
        desc = description isa AbstractString ? ": $(description)" : ""
        read = options.read_resource_tool === nothing ? "" :
            ". Read it with $(options.read_resource_tool) (server \"$(server)\")"
        detail = isempty(details) ? "" : " ($(join(details, ", ")))"
        return Any[McpTextContent("[Resource $(get(block, "uri", "")) \"$(title)\"$(detail)$(desc)$(read)]")]
    elseif typ == "resource"
        return _mcp_resource_content(server, get(block, "resource", nothing), options)
    end
    return Any[_block_to_llm(block)]
end

"""
    to_mcp_model_content(server, result; save_output=nothing, read_resource_tool=nothing)

Convert a `tools/call` result to model-facing content, saving non-text binary
resources through `save_output(data, extension)` and naming resource links with
`read_resource_tool`.
"""
function to_mcp_model_content(server::AbstractString, result;
                              save_output=nothing, read_resource_tool=nothing)
    options = McpModelContentOptions(; save_output=save_output,
                                     read_resource_tool=read_resource_tool)
    is_object(result) || return Any[McpTextContent("[invalid MCP tool result]")]
    content = get(result, "content", nothing)
    content isa AbstractVector || return to_llm_content(result)
    isempty(content) && return to_llm_content(result)
    blocks = Any[]
    for block in content
        append!(blocks, _mcp_block_content(String(server), block, options))
    end
    return blocks
end

const _MCP_SCHEMA_DATA_KEYS = Set(["const", "enum", "default", "examples"])
const _MCP_SCHEMA_MAP_KEYS = Set(["properties", "patternProperties", "dependentSchemas",
                                   "dependencies", "\$defs", "definitions"])

function _relocate_mcp_schema(schema, pointer::AbstractString)
    if schema isa AbstractVector
        return Any[_relocate_mcp_schema(item, pointer) for item in schema]
    elseif !(schema isa AbstractDict)
        return schema
    end
    out = Dict{String,Any}()
    for (key, value) in schema
        if key == "\$ref" && value isa AbstractString &&
           (value == "#" || startswith(value, "#/"))
            out[key] = pointer * value[2:end]
        elseif key in _MCP_SCHEMA_DATA_KEYS
            out[key] = value
        elseif key in _MCP_SCHEMA_MAP_KEYS && value isa AbstractDict
            out[key] = Dict{String,Any}(String(name) => _relocate_mcp_schema(sub, pointer)
                                        for (name, sub) in value)
        else
            out[key] = _relocate_mcp_schema(value, pointer)
        end
    end
    return out
end

"""
    create_mcp_result_schema(output_schema) -> Dict{String,Any}

The output schema of an MCP tool: the whole `CallToolResult`, with the tool's
own output schema as `structuredContent` and local `\$ref` values relocated.
"""
function create_mcp_result_schema(output_schema=nothing)
    structured = output_schema isa AbstractDict ?
        _relocate_mcp_schema(output_schema, "#/properties/structuredContent") :
        Dict{String,Any}()
    return Dict{String,Any}(
        "type" => "object",
        "properties" => Dict{String,Any}(
            "content" => Dict{String,Any}(
                "type" => "array",
                "items" => Dict{String,Any}(
                    "type" => "object",
                    "properties" => Dict{String,Any}(
                        "type" => Dict{String,Any}("enum" => Any["text", "image", "audio", "resource_link", "resource"]),
                        "text" => Dict{String,Any}("type" => "string"),
                        "data" => Dict{String,Any}("type" => "string"),
                        "mimeType" => Dict{String,Any}("type" => "string"),
                    ),
                    "required" => Any["type"],
                    "additionalProperties" => true,
                ),
            ),
            "structuredContent" => structured,
            "isError" => Dict{String,Any}("type" => "boolean"),
        ),
        "required" => Any["content"],
        "additionalProperties" => true,
    )
end
