const LOG_TAG = "ai_schema"

const _VALIDATOR_CACHE = IdDict{Any,PiSchema.Validator}()
const _VALIDATOR_LOCK = ReentrantLock()

function _dotted_path(path::AbstractString)
    isempty(path) && return "root"
    return join((replace(replace(segment, "~1" => "/"), "~0" => "~")
                 for segment in split(path[2:end], '/')), ".")
end

function _compiled_validator(schema::AbstractDict)
    return lock(_VALIDATOR_LOCK) do
        get!(_VALIDATOR_CACHE, schema) do
            PiSchema.compile(schema;
                             formats = PiSchema.formats,
                             coerce = true,
                             unresolved_refs = :reject)
        end
    end
end

"""
    validate_arguments(tool_name, schema, args) -> Dict{String,Any}

Validate decoded tool-call `args` against the JSON Schema `schema` and return
the coerced arguments as a plain `Dict{String,Any}`.

Validation uses `PiSchema` with formats, coercion, and dangling references
rejected only at their location. The compiled validator is cached per schema
object. The thrown message lists dotted argument paths (the JSON Pointer
`/items/0/name` becomes `items.0.name`) and the received arguments.

# Throws
- `ArgumentError`: `args` is not an object, or violates `schema`.
"""
function validate_arguments(tool_name::AbstractString, schema::AbstractDict, args)
    args isa AbstractDict ||
        throw(ArgumentError("Invalid arguments for tool $(tool_name): arguments must be an object"))
    validator = _compiled_validator(schema)
    result = PiSchema.parse(validator, args)
    result.ok && return Dict{String,Any}(String(k) => v for (k, v) in result.value)
    details = join(("  - " * _dotted_path(error.path) * ": " * error.message
                    for error in result.errors), "\n")
    throw(ArgumentError("Validation failed for tool \"$(tool_name)\":\n$(details)\n\n" *
                        "Received arguments:\n$(json_write(args))"))
end

function validate_arguments(tool_name::AbstractString, schema, args)
    isa(schema, AbstractDict) ||
        throw(ArgumentError("Invalid arguments for tool $(tool_name): schema must be an object"))
    return validate_arguments(tool_name, Dict{String,Any}(String(k) => plain(v) for (k, v) in schema), args)
end
