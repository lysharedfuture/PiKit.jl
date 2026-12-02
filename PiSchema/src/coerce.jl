# Type coercion used for model-generated tool arguments.

function _schema_types(schema)
    schema isa AbstractDict || return String[]
    spec = get(schema, "type", nothing)
    spec === nothing && return String[]
    spec isa AbstractVector && return String[String(t) for t in spec]
    return String[String(spec)]
end

function _allows_null(schema)
    schema === true && return true
    schema isa AbstractDict || return false
    "null" in _schema_types(schema) && return true
    get(schema, "const", nothing) === nothing && haskey(schema, "const") && return true
    enum = get(schema, "enum", nothing)
    enum isa AbstractVector && any(value -> value === nothing, enum) && return true
    anyof = get(schema, "anyOf", nothing)
    anyof isa AbstractVector && any(_allows_null, anyof) && return true
    return false
end

function _deref(validator::Validator, schema)
    schema isa AbstractDict || return schema
    reference = get(schema, "\$ref", nothing)
    reference isa AbstractString || return schema
    target, ok = _resolve_ref(validator, schema, reference)
    return ok ? target : schema
end

function _allows_undefined(schema)
    schema === true && return true
    schema isa AbstractDict || return false
    "undefined" in _schema_types(schema) && return true
    get(schema, "const", nothing) === missing && haskey(schema, "const") && return true
    enum = get(schema, "enum", nothing)
    enum isa AbstractVector && any(value -> value === missing, enum) && return true
    anyof = get(schema, "anyOf", nothing)
    anyof isa AbstractVector && any(_allows_undefined, anyof) && return true
    return false
end

function _coerce_value(validator::Validator, schema, value)
    schema = _deref(validator, schema)
    schema isa AbstractDict || return value
    types = _schema_types(schema)

    if value === missing
        return missing
    end

    if _json_string(value)
        text = String(value)
        if "bigint" in types
            parsed = tryparse(BigInt, text)
            parsed !== nothing && return parsed
        end
        if "undefined" in types && lowercase(text) in ("undefined", "null")
            return missing
        end
        if "integer" in types && !("number" in types)
            parsed = tryparse(Int, text)
            parsed !== nothing && return parsed
            parsed_float = tryparse(Float64, text)
            parsed_float !== nothing && isinteger(parsed_float) && return parsed_float
        elseif "number" in types
            parsed = tryparse(Float64, text)
            parsed !== nothing && return parsed
            parsed_int = tryparse(Int, text)
            parsed_int !== nothing && return parsed_int
        elseif "boolean" in types
            lowercase(text) == "true" && return true
            lowercase(text) == "false" && return false
        elseif "null" in types
            lowercase(text) == "null" && return nothing
        end
        if "array" in types && !("string" in types)
            return [_coerce_value(validator, get(schema, "items", true), value)]
        end
    end

    if _json_number(value) && "bigint" in types && isinteger(value)
        return BigInt(value)
    end
    if value === nothing && "undefined" in types
        return missing
    end

    if _json_object(value)
        properties = get(schema, "properties", Dict{String,Any}())
        required = Set(String[String(name) for name in get(schema, "required", String[])])
        output = Dict{String,Any}(String(k) => v for (k, v) in value)
        if properties isa AbstractDict
            for (name, subschema) in properties
                haskey(output, name) || continue
                coerced = _coerce_value(validator, subschema, output[name])
                if coerced === nothing && !(name in required) && !_allows_null(subschema)
                    delete!(output, name)
                elseif coerced === missing && !(name in required)
                    delete!(output, name)
                else
                    output[name] = coerced
                end
            end
        end
        additional = get(schema, "additionalProperties", nothing)
        if additional isa AbstractDict
            for name in keys(output)
                props = properties isa AbstractDict ? properties : Dict{String,Any}()
                haskey(props, name) && continue
                output[name] = _coerce_value(validator, additional, output[name])
            end
        end
        return output
    end

    if _json_array(value)
        output = Any[item for item in value]
        if haskey(schema, "prefixItems") && schema["prefixItems"] isa AbstractVector
            for (index, subschema) in enumerate(schema["prefixItems"])
                index > length(output) && break
                output[index] = _coerce_value(validator, subschema, output[index])
            end
        end
        if haskey(schema, "items") && !(schema["items"] isa AbstractVector)
            for index in eachindex(output)
                output[index] = _coerce_value(validator, schema["items"], output[index])
            end
        end
        return output
    end

    if "array" in types && !_json_array(value)
        return [_coerce_value(validator, get(schema, "items", true), value)]
    end
    if "string" in types && _json_number(value)
        return string(value)
    end

    return value
end

"""
    coerce(validator, value)

Apply schema-guided type conversion without validating. Containers are copied;
`value` is not mutated. Requires `compile(...; coerce = true)`.
"""
function coerce(validator::Validator, value)
    validator.coerce ||
        throw(ArgumentError("coercion is disabled; compile with coerce = true"))
    return _coerce_value(validator, validator.root, value)
end

"""
    parse(validator, value) -> (ok, value, errors)

Coerce `value` with [`coerce`](@ref) and then validate it. Returns
`(ok = true, value = converted, errors = ValidationError[])` or
`(ok = false, value = converted, errors = ...)`.
"""
function parse(validator::Validator, value)
    converted = validator.coerce ? _coerce_value(validator, validator.root, value) : deepcopy(value)
    ctx = EvalContext(validator)
    result = _eval(ctx, validator.root, converted, "")
    return (ok = result.valid, value = converted,
            errors = result.valid ? ValidationError[] : result.errors)
end
