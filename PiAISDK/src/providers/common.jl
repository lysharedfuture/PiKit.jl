const LOG_TAG = "ai_provider_common"

function system_text(msg::SystemMessage)
    parts = String[]
    msg.content isa AbstractString && !isempty(msg.content) && push!(parts, msg.content)
    msg.content isa AbstractVector && for c in msg.content
        c isa TextContent && push!(parts, c.text)
    end
    if msg.sections !== nothing
        for (_, v) in msg.sections
            v === nothing || push!(parts, v)
        end
    end
    return join(parts, "\n\n")
end

function content_text(content)
    parts = String[]
    for c in content
        c isa TextContent && push!(parts, c.text)
    end
    return join(parts, "\n")
end

function current_tools(messages)
    tools = Dict{String,Dict{String,Any}}()
    for m in messages
        m isa SystemMessage || continue
        for t in m.tools_added
            name = get(t, "name", nothing)
            name === nothing || (tools[String(name)] = Dict{String,Any}(String(k) => plain(v) for (k, v) in t))
        end
        for t in m.tools_removed
            name = get(t, "name", nothing)
            name === nothing || delete!(tools, String(name))
        end
    end
    return collect(values(tools))
end

function tool_declaration_json(t)
    if t isa ToolDeclaration
        d = Dict{String,Any}("name" => t.name, "description" => t.description, "parameters" => t.parameters)
        t.constrained_sampling === nothing || (d["constrained_sampling"] = constrained_sampling_json(t.constrained_sampling))
        return d
    end
    return Dict{String,Any}(String(k) => plain(v) for (k, v) in t)
end

"""
    constrained_sampling_json(config) -> Dict{String,Any}

Serialize a [`ConstrainedSampling`](@ref) for tool declarations carried in
messages and session JSON.
"""
function constrained_sampling_json(config::ConstrainedSampling)
    return Dict{String,Any}("type" => String(config.type),
                            "strict" => String(config.strict),
                            "variants" => Dict{String,Any}(config.variants))
end

function _sampling_config(t)
    config = t isa ToolDeclaration ? t.constrained_sampling : get(t, "constrained_sampling", nothing)
    config isa ConstrainedSampling && return config
    config isa AbstractDict || return nothing
    type = Symbol(get(config, "type", ""))
    type in (:json_schema, :grammar) || return nothing
    strict = Symbol(get(config, "strict", "prefer"))
    variants = get(config, "variants", Dict{String,Any}())
    return ConstrainedSampling(type, strict, variants isa AbstractDict ? variants : Dict{String,Any}())
end

function _tool_name(t)
    return t isa ToolDeclaration ? t.name : String(get(t, "name", "tool"))
end

function _tool_parameters(t)
    params = t isa ToolDeclaration ? t.parameters : get(t, "parameters", Dict{String,Any}("type" => "object"))
    return params isa AbstractDict ? params : Dict{String,Any}("type" => "object")
end

"""
    strict_tool_parameters(t, model) -> (parameters, strict)

Resolve `constrained_sampling` for a JSON-schema tool. `strict` is `true`,
`false`, or `nothing` (provider does not support strict mode). `:require`
throws instead of silently returning an unconstrained declaration.
"""
function strict_tool_parameters(t, model; supports_default = true)
    config = _sampling_config(t)
    params = _tool_parameters(t)
    config === nothing && return params, nothing
    config.type === :json_schema || return params, nothing
    supports = _compat(model, "supportsStrictMode", supports_default) !== false
    required = config.strict === :require
    if !supports
        required && throw(ArgumentError("Tool \"$(_tool_name(t))\" requires JSON-schema constrained sampling, but strict tools are unsupported"))
        return params, nothing
    end
    try
        hook = _compat(model, "unsupportedStrictKeyword", nothing)
        strict = PiSchema.make_strict_json_schema(params; is_unsupported_keyword = hook)
        return strict, true
    catch err
        required && throw(ArgumentError("Tool \"$(_tool_name(t))\" requires JSON-schema constrained sampling, but $(sprint(showerror, err))"))
        @debug "strict schema conversion failed; falling back" _group=LOG_TAG tool=_tool_name(t) error=sprint(showerror, err)
        return params, nothing
    end
end

"""
    grammar_tool(t, model) -> Union{Nothing, NamedTuple}

Resolve a grammar-constrained tool. Returns `(syntax, definition, input_property)`
when the provider supports OpenAI grammar tools, otherwise `nothing`. Invalid
grammar declarations throw instead of being silently dropped.
"""
function grammar_tool(t, model)
    config = _sampling_config(t)
    config === nothing && return nothing
    config.type === :grammar || return nothing
    _compat(model, "supportsOpenAIGrammarTools", false) || return nothing
    syntax = haskey(config.variants, "openai_lark") ? "lark" :
             haskey(config.variants, "openai_regex") ? "regex" : nothing
    syntax === nothing && throw(ArgumentError("Tool \"$(_tool_name(t))\" has no supported grammar variant"))
    definition = config.variants[syntax == "lark" ? "openai_lark" : "openai_regex"]
    isempty(strip(definition)) && throw(ArgumentError("Tool \"$(_tool_name(t))\" has an empty grammar definition"))
    params = _tool_parameters(t)
    params["type"] == "object" ||
        throw(ArgumentError("grammar constrained sampling for tool \"$(_tool_name(t))\" requires an object parameter schema"))
    required = get(params, "required", nothing)
    (required isa AbstractVector && length(required) == 1 && required[1] isa AbstractString) ||
        throw(ArgumentError("grammar constrained sampling for tool \"$(_tool_name(t))\" requires exactly one required string property"))
    input_property = String(required[1])
    property = get(get(params, "properties", Dict{String,Any}()), input_property, nothing)
    (property isa AbstractDict && get(property, "type", nothing) == "string") ||
        throw(ArgumentError("grammar constrained sampling property $(input_property) must have type string"))
    return (syntax = syntax, definition = definition, input_property = input_property)
end

const _STRICT_LIMIT_SESSIONS = Set{String}()

const _STRICT_TOOL_LIMIT_MESSAGES = (
    "The compiled grammar is too large",
    "Too many strict tools (",
    "Schemas contains too many parameters with union types (",
)

is_strict_tool_limit_error(message) =
    any(text -> occursin(text, String(message)), _STRICT_TOOL_LIMIT_MESSAGES)

function mark_strict_tool_limits_exceeded(session_id)
    session_id === nothing && return nothing
    push!(_STRICT_LIMIT_SESSIONS, String(session_id))
    length(_STRICT_LIMIT_SESSIONS) > 10_000 && delete!(_STRICT_LIMIT_SESSIONS, first(_STRICT_LIMIT_SESSIONS))
    return nothing
end

has_exceeded_strict_tool_limits(session_id) =
    session_id !== nothing && String(session_id) in _STRICT_LIMIT_SESSIONS

function _compat(model::Model, key, default=nothing)
    return get(model.compat, String(key), default)
end

function _duration_ms(start_ns)
    return Int(round((time_ns() - start_ns) / 1_000_000))
end

function finished_error_message(model::Model, partial::AssistantMessage, text; stop_reason="error")
    partial.stop_reason = stop_reason
    partial.error_message = text
    return partial
end

function cache_mode(opts::StreamOptions)
    v = opts.cache_retention
    v === nothing && return "short"
    s = lowercase(String(v))
    return s in ("none", "short", "long") ? s : "short"
end

function merge_sampling_params!(body::AbstractDict, opts::StreamOptions)
    for (k, v) in opts.sampling_params
        body[String(k)] = plain(v)
    end
    return body
end
