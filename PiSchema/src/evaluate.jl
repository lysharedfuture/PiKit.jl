# Evaluation of compiled schemas.

mutable struct Result
    valid::Bool
    errors::Vector{ValidationError}
    props::Set{String}
    items::Set{Int}
    all_items::Bool
end
Result() = Result(true, ValidationError[], Set{String}(), Set{Int}(), false)

mutable struct EvalContext
    validator::Validator
    dynamic::Vector{String}
    active::Set{Tuple{UInt,UInt}}
    regexes::Dict{String,Regex}
end
function EvalContext(v::Validator)
    root_base, _ = _split_fragment(get(v.ids, v.root, ""))
    return EvalContext(v, String[root_base], Set{Tuple{UInt,UInt}}(), Dict{String,Regex}())
end

function _merge_assertions!(target::Result, source::Result)
    target.valid &= source.valid
    append!(target.errors, source.errors)
    return target
end

function _merge!(target::Result, source::Result)
    target.valid &= source.valid
    append!(target.errors, source.errors)
    union!(target.props, source.props)
    union!(target.items, source.items)
    target.all_items |= source.all_items
    return target
end

_json_object(x) = x isa AbstractDict
_json_array(x) = x isa AbstractVector
_json_string(x) = x isa AbstractString
_json_number(x) = x isa Number && !(x isa Bool) && !(x isa Complex) && isfinite(x)
_json_integer(x) = _json_number(x) && isinteger(x)

function _error!(result::Result, path::AbstractString, keyword::AbstractString, message::AbstractString)
    push!(result.errors, ValidationError(String(path), String(keyword), String(message)))
    result.valid = false
    return nothing
end

function _json_equal(a, b)
    if a === missing || b === missing
        return a === missing && b === missing
    elseif a isa Bool || b isa Bool
        return a isa Bool && b isa Bool && a == b
    elseif _json_number(a) && _json_number(b)
        return a == b
    elseif _json_string(a) && _json_string(b)
        return String(a) == String(b)
    elseif a === nothing || b === nothing
        return a === nothing && b === nothing
    elseif _json_array(a) && _json_array(b)
        length(a) == length(b) || return false
        return all(_json_equal(x, y) for (x, y) in zip(a, b))
    elseif _json_object(a) && _json_object(b)
        keys(a) == keys(b) || return false
        return all(_json_equal(a[k], b[k]) for k in keys(a))
    end
    return false
end

function _type_matches(value, name::AbstractString)
    name == "null" && return value === nothing
    name == "undefined" && return value === missing
    name == "boolean" && return value isa Bool
    name == "object" && return _json_object(value)
    name == "array" && return _json_array(value)
    name == "number" && return _json_number(value)
    name == "integer" && return _json_integer(value)
    name == "bigint" && return value isa BigInt
    name == "string" && return _json_string(value)
    return false
end

function _multiple_of(value, divisor)
    divisor == 0 && return false
    quotient = value / divisor
    isfinite(quotient) || return false
    return isapprox(quotient, round(quotient); atol = 1e-9, rtol = 0)
end

function _json_key(value)
    if value isa Bool
        return value ? "true" : "false"
    elseif value === nothing
        return "null"
    elseif _json_number(value)
        return string(value)
    elseif _json_string(value)
        return repr(String(value))
    elseif _json_array(value)
        return "[" * join((_json_key(item) for item in value), ",") * "]"
    elseif _json_object(value)
        parts = String[string(repr(String(k)), ":", _json_key(value[k])) for k in sort(collect(keys(value)))]
        return "{" * join(parts, ",") * "}"
    end
    return repr(value)
end

const _PROPERTY_ALIASES = Dict(
    "Letter" => "L", "Number" => "N", "Mark" => "M", "Punctuation" => "P",
    "Separator" => "Z", "Symbol" => "S", "Other" => "C",
    "Decimal_Number" => "Nd", "Digit" => "Nd", "digit" => "Nd", "Numeric" => "N",
    "Uppercase_Letter" => "Lu", "Lowercase_Letter" => "Ll", "Titlecase_Letter" => "Lt",
    "Modifier_Letter" => "Lm", "Other_Letter" => "Lo", "Cased_Letter" => "LC",
    "Spacing_Mark" => "Mc", "Enclosing_Mark" => "Me", "Nonspacing_Mark" => "Mn",
    "Connector_Punctuation" => "Pc", "Dash_Punctuation" => "Pd",
    "Close_Punctuation" => "Pe", "Final_Punctuation" => "Pf", "Initial_Punctuation" => "Pi",
    "Other_Punctuation" => "Po", "Open_Punctuation" => "Ps",
    "Currency_Symbol" => "Sc", "Modifier_Symbol" => "Sk", "Math_Symbol" => "Sm",
    "Other_Symbol" => "So", "Line_Separator" => "Zl", "Paragraph_Separator" => "Zp",
    "Space_Separator" => "Zs", "Control" => "Cc", "Format" => "Cf",
    "Surrogate" => "Cs", "Private_Use" => "Co", "Unassigned" => "Cn",
)

function _translate_pattern(pattern::AbstractString)
    text = String(pattern)
    for (name, short) in _PROPERTY_ALIASES
        text = replace(text, "\\p{" * name * "}" => "\\p{" * short * "}")
        text = replace(text, "\\P{" * name * "}" => "\\P{" * short * "}")
    end
    # ECMAScript character classes are ASCII-only; Julia compiles PCRE2 with UCP.
    text = replace(text, "\\d" => "[0-9]", "\\D" => "[^0-9]",
                         "\\w" => "[A-Za-z0-9_]", "\\W" => "[^A-Za-z0-9_]",
                         "\\s" => "[\\t\\n\\v\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]",
                         "\\S" => "[^\\t\\n\\v\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]")
    # ECMAScript `$` matches only at the very end of the input.
    output = IOBuffer()
    escaped = false
    in_class = false
    for character in text
        if escaped
            print(output, character)
            escaped = false
            continue
        end
        if character == '\\'
            print(output, character)
            escaped = true
        elseif character == '['
            in_class = true
            print(output, character)
        elseif character == ']'
            in_class = false
            print(output, character)
        elseif character == '$' && !in_class
            print(output, "\\z")
        else
            print(output, character)
        end
    end
    return String(take!(output))
end

function _regex(ctx::EvalContext, pattern::AbstractString)
    haskey(ctx.regexes, pattern) && return ctx.regexes[pattern]
    compiled = try
        Regex(_translate_pattern(pattern))
    catch err
        throw(UnsupportedSchemaError("unsupported regular expression $(repr(pattern)): $(sprint(showerror, err))"))
    end
    ctx.regexes[pattern] = compiled
    return compiled
end

function _eval_ref(ctx::EvalContext, schema, target, instance, path)
    pair = (objectid(target), objectid(instance))
    pair in ctx.active && return Result()
    push!(ctx.active, pair)
    resource, _ = _split_fragment(get(ctx.validator.ids, target, ""))
    push!(ctx.dynamic, resource)
    try
        return _eval(ctx, target, instance, path)
    finally
        isempty(ctx.dynamic) || pop!(ctx.dynamic)
        delete!(ctx.active, pair)
    end
end

function _eval(ctx::EvalContext, schema, instance, path::AbstractString)
    pushed = schema isa AbstractDict && haskey(schema, "\$id")
    if pushed
        resource, _ = _split_fragment(get(ctx.validator.ids, schema, ""))
        push!(ctx.dynamic, resource)
    end
    try
        return _eval_body(ctx, schema, instance, path)
    finally
        pushed && !isempty(ctx.dynamic) && pop!(ctx.dynamic)
    end
end

function _eval_body(ctx::EvalContext, schema, instance, path::AbstractString)
    result = Result()
    if schema === true
        return result
    elseif schema === false
        _error!(result, path, "false schema", "no value is valid")
        return result
    elseif !(schema isa AbstractDict)
        return result
    end
    get(schema, "__pikit_unresolved__", false) === true &&
        (_error!(result, path, "unresolved reference", "the schema references a missing document or anchor"); return result)

    draft = ctx.validator.draft

    if haskey(schema, "\$ref") && schema["\$ref"] isa AbstractString
        target, ok = _resolve_ref(ctx.validator, schema, schema["\$ref"])
        if !ok
            _error!(result, path, "unresolved reference", "cannot resolve $(repr(schema["\$ref"]))")
        else
            _merge!(result, _eval_ref(ctx, schema, target, instance, path))
        end
        draft === :draft7 && return result
    end

    if haskey(schema, "\$dynamicRef") && schema["\$dynamicRef"] isa AbstractString
        target, ok = _resolve_dynamic(ctx.validator, schema, schema["\$dynamicRef"], ctx.dynamic)
        if !ok
            _error!(result, path, "unresolved reference", "cannot resolve $(repr(schema["\$dynamicRef"]))")
        else
            _merge!(result, _eval_ref(ctx, schema, target, instance, path))
        end
    end

    # --- type / enum / const ----------------------------------------------
    if haskey(schema, "type")
        type_spec = schema["type"]
        names = type_spec isa AbstractVector ? String[String(t) for t in type_spec] : String[String(type_spec)]
        any(_type_matches(instance, name) for name in names) ||
            _error!(result, path, "type", "expected type $(join(names, " | ")), got $(typeof(instance))")
    end
    if haskey(schema, "enum")
        enum = schema["enum"]
        any(_json_equal(instance, candidate) for candidate in enum) ||
            _error!(result, path, "enum", "value is not one of the enum members")
    end
    if haskey(schema, "const")
        _json_equal(instance, schema["const"]) ||
            _error!(result, path, "const", "value does not equal the constant")
    end

    # --- numeric -----------------------------------------------------------
    if _json_number(instance)
        if haskey(schema, "multipleOf") && _json_number(schema["multipleOf"])
            _multiple_of(instance, schema["multipleOf"]) ||
                _error!(result, path, "multipleOf", "value is not a multiple of $(schema["multipleOf"])")
        end
        if draft === :draft7
            haskey(schema, "maximum") && _json_number(schema["maximum"]) && instance > schema["maximum"] &&
                _error!(result, path, "maximum", "value exceeds maximum")
            haskey(schema, "minimum") && _json_number(schema["minimum"]) && instance < schema["minimum"] &&
                _error!(result, path, "minimum", "value is below minimum")
            haskey(schema, "exclusiveMaximum") && _json_number(schema["exclusiveMaximum"]) && instance >= schema["exclusiveMaximum"] &&
                _error!(result, path, "exclusiveMaximum", "value must be below exclusiveMaximum")
            haskey(schema, "exclusiveMinimum") && _json_number(schema["exclusiveMinimum"]) && instance <= schema["exclusiveMinimum"] &&
                _error!(result, path, "exclusiveMinimum", "value must be above exclusiveMinimum")
        else
            haskey(schema, "maximum") && _json_number(schema["maximum"]) && instance > schema["maximum"] &&
                _error!(result, path, "maximum", "value exceeds maximum")
            haskey(schema, "exclusiveMaximum") && _json_number(schema["exclusiveMaximum"]) && instance >= schema["exclusiveMaximum"] &&
                _error!(result, path, "exclusiveMaximum", "value must be below exclusiveMaximum")
            haskey(schema, "minimum") && _json_number(schema["minimum"]) && instance < schema["minimum"] &&
                _error!(result, path, "minimum", "value is below minimum")
            haskey(schema, "exclusiveMinimum") && _json_number(schema["exclusiveMinimum"]) && instance <= schema["exclusiveMinimum"] &&
                _error!(result, path, "exclusiveMinimum", "value must be above exclusiveMinimum")
        end
    end

    # --- string ------------------------------------------------------------
    if _json_string(instance)
        length_in_chars = length(instance)
        haskey(schema, "maxLength") && _json_integer(schema["maxLength"]) && length_in_chars > schema["maxLength"] &&
            _error!(result, path, "maxLength", "string is too long")
        haskey(schema, "minLength") && _json_integer(schema["minLength"]) && length_in_chars < schema["minLength"] &&
            _error!(result, path, "minLength", "string is too short")
        if haskey(schema, "pattern") && schema["pattern"] isa AbstractString
            occursin(_regex(ctx, schema["pattern"]), instance) ||
                _error!(result, path, "pattern", "string does not match the pattern")
        end
        if haskey(schema, "format") && schema["format"] isa AbstractString && ctx.validator.format_checkers !== nothing
            checker = get(ctx.validator.format_checkers, schema["format"], nothing)
            if checker isa Function
                checker(instance) || _error!(result, path, "format", "string does not satisfy format $(schema["format"])")
            elseif checker !== nothing
                _error!(result, path, "format", "format checker for $(schema["format"]) is not callable")
            end
        end
    end

    # --- array -------------------------------------------------------------
    if _json_array(instance)
        haskey(schema, "maxItems") && length(instance) > schema["maxItems"] &&
            _error!(result, path, "maxItems", "array has too many items")
        haskey(schema, "minItems") && length(instance) < schema["minItems"] &&
            _error!(result, path, "minItems", "array has too few items")
        if get(schema, "uniqueItems", false) === true && length(instance) > 1
            seen = Set{String}()
            for item in instance
                key = _json_key(item)
                key in seen && _error!(result, path, "uniqueItems", "array items are not unique")
                key in seen || push!(seen, key)
            end
        end

        start_index = 1
        if draft === :draft2020_12 && haskey(schema, "prefixItems") && schema["prefixItems"] isa AbstractVector
            for (index, subschema) in enumerate(schema["prefixItems"])
                index > length(instance) && break
                _merge_assertions!(result, _eval(ctx, subschema, instance[index], _child(path, index - 1)))
                push!(result.items, index)
                start_index = index + 1
            end
        end

        if draft === :draft7 && haskey(schema, "items") && schema["items"] isa AbstractVector
            for (index, subschema) in enumerate(schema["items"])
                index > length(instance) && break
                _merge_assertions!(result, _eval(ctx, subschema, instance[index], _child(path, index - 1)))
                push!(result.items, index)
                start_index = index + 1
            end
            if haskey(schema, "additionalItems") && start_index <= length(instance)
                for index in start_index:length(instance)
                    _merge_assertions!(result, _eval(ctx, schema["additionalItems"], instance[index], _child(path, index - 1)))
                    push!(result.items, index)
                end
            end
        elseif haskey(schema, "items")
            for index in start_index:length(instance)
                _merge_assertions!(result, _eval(ctx, schema["items"], instance[index], _child(path, index - 1)))
                push!(result.items, index)
            end
        end

        if haskey(schema, "contains")
            matches = Int[]
            for index in eachindex(instance)
                branch = _eval(ctx, schema["contains"], instance[index], _child(path, index - 1))
                branch.valid && push!(matches, index)
            end
            minimum = draft === :draft2020_12 ? get(schema, "minContains", 1) : 1
            maximum = draft === :draft2020_12 ? get(schema, "maxContains", nothing) : nothing
            length(matches) < minimum &&
                _error!(result, path, "contains", "array does not contain enough matching items")
            maximum !== nothing && length(matches) > maximum &&
                _error!(result, path, "maxContains", "array contains too many matching items")
            union!(result.items, matches)
        end
    end

    # --- object ------------------------------------------------------------
    if _json_object(instance)
        required = haskey(schema, "required") && schema["required"] isa AbstractVector ?
            Set(String[String(name) for name in schema["required"]]) : Set{String}()
        haskey(schema, "maxProperties") && length(instance) > schema["maxProperties"] &&
            _error!(result, path, "maxProperties", "object has too many properties")
        haskey(schema, "minProperties") && length(instance) < schema["minProperties"] &&
            _error!(result, path, "minProperties", "object has too few properties")

        if haskey(schema, "required") && schema["required"] isa AbstractVector
            for name in schema["required"]
                haskey(instance, name) ||
                    _error!(result, _child(path, name), "required", "required property is missing")
            end
        end

        if haskey(schema, "propertyNames")
            for name in keys(instance)
                _merge!(result, _eval(ctx, schema["propertyNames"], String(name), path))
            end
        end

        if haskey(schema, "properties") && schema["properties"] isa AbstractDict
            for (name, subschema) in schema["properties"]
                haskey(instance, name) || continue
                instance[name] === missing && !(String(name) in required) && continue
                _merge_assertions!(result, _eval(ctx, subschema, instance[name], _child(path, name)))
                push!(result.props, String(name))
            end
        end

        if haskey(schema, "patternProperties") && schema["patternProperties"] isa AbstractDict
            for (pattern, subschema) in schema["patternProperties"]
                regex = _regex(ctx, pattern)
                for (name, value) in instance
                    value === missing && continue
                    occursin(regex, name) || continue
                    _merge_assertions!(result, _eval(ctx, subschema, value, _child(path, name)))
                    push!(result.props, String(name))
                end
            end
        end

        if haskey(schema, "additionalProperties")
            additional = schema["additionalProperties"]
            for (name, value) in instance
                name in result.props && continue
                value === missing && continue
                if additional === false
                    _error!(result, _child(path, name), "additionalProperties",
                            "additional property is not allowed")
                else
                    _merge_assertions!(result, _eval(ctx, additional, value, _child(path, name)))
                    push!(result.props, String(name))
                end
            end
        end

        if haskey(schema, "dependencies") && schema["dependencies"] isa AbstractDict
            for (name, dependency) in schema["dependencies"]
                haskey(instance, name) || continue
                if dependency isa AbstractVector
                    for required in dependency
                        haskey(instance, required) ||
                            _error!(result, _child(path, required), "dependencies", "dependent property is missing")
                    end
                else
                    _merge!(result, _eval(ctx, dependency, instance, path))
                end
            end
        else
            if haskey(schema, "dependentRequired") && schema["dependentRequired"] isa AbstractDict
                for (name, required) in schema["dependentRequired"]
                    haskey(instance, name) || continue
                    for property in required
                        haskey(instance, property) ||
                            _error!(result, _child(path, property), "dependentRequired", "dependent property is missing")
                    end
                end
            end
            if haskey(schema, "dependentSchemas") && schema["dependentSchemas"] isa AbstractDict
                for (name, subschema) in schema["dependentSchemas"]
                    haskey(instance, name) || continue
                    _merge!(result, _eval(ctx, subschema, instance, path))
                end
            end
        end
    end

    # --- applicators -------------------------------------------------------
    if haskey(schema, "allOf") && schema["allOf"] isa AbstractVector
        for subschema in schema["allOf"]
            _merge!(result, _eval(ctx, subschema, instance, path))
        end
    end

    if haskey(schema, "anyOf") && schema["anyOf"] isa AbstractVector
        matched = false
        for subschema in schema["anyOf"]
            branch = _eval(ctx, subschema, instance, path)
            if branch.valid
                union!(result.props, branch.props)
                union!(result.items, branch.items)
                result.all_items |= branch.all_items
                matched = true
            end
        end
        matched || _error!(result, path, "anyOf", "value does not match any branch")
    end

    if haskey(schema, "oneOf") && schema["oneOf"] isa AbstractVector
        matches = Result[]
        for subschema in schema["oneOf"]
            branch = _eval(ctx, subschema, instance, path)
            branch.valid && push!(matches, branch)
        end
        if length(matches) == 1
            _merge!(result, matches[1])
        else
            _error!(result, path, "oneOf", "value must match exactly one branch")
        end
    end

    if haskey(schema, "not")
        branch = _eval(ctx, schema["not"], instance, path)
        branch.valid && _error!(result, path, "not", "value must not match the schema")
    end

    if haskey(schema, "if")
        condition = _eval(ctx, schema["if"], instance, path)
        if condition.valid
            union!(result.props, condition.props)
            union!(result.items, condition.items)
            result.all_items |= condition.all_items
            haskey(schema, "then") && _merge!(result, _eval(ctx, schema["then"], instance, path))
        else
            haskey(schema, "else") && _merge!(result, _eval(ctx, schema["else"], instance, path))
        end
    end

    # --- unevaluated -------------------------------------------------------
    if _json_array(instance) && haskey(schema, "unevaluatedItems") && !result.all_items
        for index in eachindex(instance)
            index in result.items && continue
            _merge!(result, _eval(ctx, schema["unevaluatedItems"], instance[index], _child(path, index - 1)))
            push!(result.items, index)
        end
    end

    if _json_object(instance) && haskey(schema, "unevaluatedProperties")
        for (name, value) in instance
            name in result.props && continue
            _merge!(result, _eval(ctx, schema["unevaluatedProperties"], value, _child(path, name)))
            push!(result.props, String(name))
        end
    end

    if result.valid
        empty!(result.errors)
    end
    return result
end

"""
    check(validator, value) -> Bool

Return whether `value` validates against the compiled schema.
"""
function check(validator::Validator, value)
    ctx = EvalContext(validator)
    return _eval(ctx, validator.root, value, "").valid
end

"""
    errors(validator, value) -> Vector{ValidationError}

Return all validation errors; empty exactly when [`check`](@ref) is `true`.
"""
function errors(validator::Validator, value)
    ctx = EvalContext(validator)
    result = _eval(ctx, validator.root, value, "")
    return result.valid ? ValidationError[] : result.errors
end

"""
    validate(validator, value)

Check without coercion. Returns a named tuple `(ok, value, errors)`; `value` is
the original value.
"""
function validate(validator::Validator, value)
    errs = errors(validator, value)
    return (ok = isempty(errs), value = value, errors = errs)
end

"""
    equal(a, b) -> Bool

JSON equality used by `const`, `enum`, and `uniqueItems`.
"""
equal(a, b) = _json_equal(a, b)
