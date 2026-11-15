# Conversion of tool parameter schemas to the provider strict subset, matching
# upstream pi-ai's makeStrictJsonSchema semantics.

const UNSUPPORTED_STRICT_KEYS = [
    "\$ref", "\$defs", "definitions", "allOf", "oneOf", "patternProperties",
    "dependentSchemas", "dependencies", "unevaluatedProperties", "propertyNames",
    "contains", "prefixItems", "not", "if", "then", "else",
]

function _structured_schema(schema)
    schema isa AbstractDict || return false
    types = _schema_types(schema)
    return "object" in types || "array" in types ||
           haskey(schema, "properties") || haskey(schema, "items")
end

function _strict_node!(schema, is_unsupported_keyword)
    schema isa AbstractDict ||
        throw(UnsupportedSchemaError("boolean schemas are unsupported in strict mode"))
    for key in UNSUPPORTED_STRICT_KEYS
        haskey(schema, key) &&
            throw(UnsupportedSchemaError("$(key) schemas are unsupported in strict mode"))
    end
    if is_unsupported_keyword isa Function
        for (key, value) in schema
            is_unsupported_keyword(key, value) &&
                throw(UnsupportedSchemaError("$(key) is unsupported by this provider's strict mode"))
        end
    end

    if haskey(schema, "anyOf")
        anyof = schema["anyOf"]
        (anyof isa AbstractVector && !isempty(anyof)) ||
            throw(UnsupportedSchemaError("anyOf must contain at least one schema"))
        for variant in anyof
            _structured_schema(variant) &&
                throw(UnsupportedSchemaError("object and array unions are unsupported in strict mode"))
            _strict_node!(variant, is_unsupported_keyword)
        end
    end

    if haskey(schema, "items")
        items = schema["items"]
        items isa AbstractVector &&
            throw(UnsupportedSchemaError("tuple schemas are unsupported in strict mode"))
        _strict_node!(items, is_unsupported_keyword)
    end

    is_object = "object" in _schema_types(schema)
    if haskey(schema, "properties") && !is_object
        throw(UnsupportedSchemaError("properties require type object"))
    end
    !is_object && return schema

    if haskey(schema, "additionalProperties") && schema["additionalProperties"] !== false
        throw(UnsupportedSchemaError("schema-valued or true additionalProperties is unsupported"))
    end
    if haskey(schema, "properties") && !(schema["properties"] isa AbstractDict)
        throw(UnsupportedSchemaError("object properties must be a schema map"))
    end
    required = get(schema, "required", nothing)
    if required !== nothing && !(required isa AbstractVector && all(name -> name isa AbstractString, required))
        throw(UnsupportedSchemaError("object required must be a string array"))
    end

    properties = get(schema, "properties", Dict{String,Any}())
    names = String[String(name) for name in keys(properties)]
    required_set = Set(String[String(name) for name in (required === nothing ? String[] : required)])
    for name in required_set
        name in names ||
            throw(UnsupportedSchemaError("required contains an unknown property $(repr(name))"))
    end
    for name in names
        property = properties[name]
        _strict_node!(property, is_unsupported_keyword)
        if !(name in required_set) && !_allows_null(property)
            properties[name] = Dict{String,Any}("anyOf" => Any[property, Dict{String,Any}("type" => "null")])
        end
    end
    schema["required"] = names
    schema["additionalProperties"] = false
    return schema
end

"""
    make_strict_json_schema(schema; is_unsupported_keyword = nothing)

Convert a tool parameter schema to the strict subset accepted by provider
constrained sampling. The input is not mutated.

# Throws
- `UnsupportedSchemaError`: boolean root, non-object root, unsupported keyword,
  tuple `items`, structured `anyOf`, or schema-valued `additionalProperties`.
"""
function make_strict_json_schema(schema; is_unsupported_keyword = nothing)
    cloned = _plain(schema)
    cloned isa AbstractDict ||
        throw(UnsupportedSchemaError("root schema must have type object"))
    "object" in _schema_types(cloned) ||
        throw(UnsupportedSchemaError("root schema must have type object"))
    _strict_node!(cloned, is_unsupported_keyword)
    "object" in _schema_types(cloned) ||
        throw(UnsupportedSchemaError("root schema must have type object"))
    return cloned
end
