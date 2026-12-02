module PiSchema

export Validator, ValidationError, compile, check, errors, coerce, parse,
       make_strict_json_schema, formats, UnsupportedSchemaError,
       bigint, undefined, unsafe, recursive, equal, validate

"""
    ValidationError(path, keyword, message)

One validation failure. `path` is a JSON Pointer (`""` for the root),
`keyword` is the failing keyword, and `message` is human-readable.
"""
struct ValidationError
    path::String
    keyword::String
    message::String
end

function Base.show(io::IO, e::ValidationError)
    print(io, "ValidationError(", repr(e.path), ", ", repr(e.keyword), ", ", repr(e.message), ")")
end

"""
    UnsupportedSchemaError(message)

Raised for schemas or regular expressions that PiSchema refuses to interpret
instead of silently accepting a different language.
"""
struct UnsupportedSchemaError <: Exception
    message::String
end
Base.showerror(io::IO, e::UnsupportedSchemaError) = print(io, e.message)

"""
    Validator

Compiled JSON Schema. Build it with [`compile`](@ref); `check(validator, value)`
returns a `Bool` and `errors(validator, value)` returns `ValidationError[]`.
"""
struct Validator
    root::Any
    draft::Symbol
    format_checkers::Union{Nothing,AbstractDict}
    docs::Dict{String,Any}
    ids::IdDict{Any,String}
    anchors::Dict{Tuple{String,String},Any}
    dynamic_anchors::Dict{Tuple{String,String},Any}
    resource_anchors::Dict{String,Dict{String,Any}}
    unresolved_refs::Symbol
    coerce::Bool
end

function _draft(draft::Symbol)
    draft in (:draft2020_12, :draft_2020_12) && return :draft2020_12
    draft in (:draft7, :draft_7) && return :draft7
    throw(ArgumentError("unsupported JSON Schema draft $(repr(draft)); use :draft2020_12 or :draft7"))
end

# ---------------------------------------------------------------------------
# URI handling (RFC 3986 subset used by $id/$ref resolution).

function _split_fragment(uri::AbstractString)
    i = findfirst('#', uri)
    i === nothing && return String(uri), ""
    return String(uri[1:i-1]), String(uri[i+1:end])
end

function _strip_fragment(uri::AbstractString)
    return first(_split_fragment(uri))
end

function _remove_dot_segments(path::AbstractString)
    isempty(path) && return ""
    absolute = startswith(path, "/")
    trailing = endswith(path, "/") || endswith(path, "/.") || endswith(path, "/..")
    segments = String[]
    for segment in split(path, '/')
        (isempty(segment) || segment == ".") && continue
        if segment == ".."
            isempty(segments) || pop!(segments)
        else
            push!(segments, segment)
        end
    end
    out = (absolute ? "/" : "") * join(segments, "/")
    (trailing && (isempty(out) || !endswith(out, "/"))) && (out *= "/")
    return out
end

function _resolve_uri(base::AbstractString, reference::AbstractString)
    ref = String(reference)
    if occursin(r"^[A-Za-z][A-Za-z0-9+.-]*:", ref)
        doc, frag = _split_fragment(ref)
        return _normalize_uri(doc) * (isempty(frag) ? "" : "#" * frag)
    end
    base_doc, _ = _split_fragment(base)
    if startswith(ref, "#")
        return _normalize_uri(base_doc) * ref
    end
    reference_doc, frag = _split_fragment(ref)
    scheme_authority = ""
    base_path = base_doc
    m = match(r"^([A-Za-z][A-Za-z0-9+.-]*://[^/]*)(.*)$", base_doc)
    if m !== nothing
        scheme_authority = m.captures[1]
        base_path = m.captures[2]
    else
        m2 = match(r"^([A-Za-z][A-Za-z0-9+.-]*:)(.*)$", base_doc)
        if m2 !== nothing
            scheme_authority = m2.captures[1]
            base_path = m2.captures[2]
        end
    end
    if startswith(reference_doc, "/")
        path = _remove_dot_segments(reference_doc)
    elseif isempty(reference_doc)
        path = base_path
    else
        dir = base_path
        last_slash = findlast('/', dir)
        dir = last_slash === nothing ? "" : dir[1:last_slash]
        path = _remove_dot_segments(dir * reference_doc)
        startswith(base_path, "/") && !startswith(path, "/") && (path = "/" * path)
    end
    uri = scheme_authority * path
    isempty(frag) || (uri *= "#" * frag)
    return _normalize_uri(uri)
end

function _percent_decode(text::AbstractString)
    occursin('%', text) || return String(text)
    bytes = UInt8[]
    i = firstindex(text)
    while i <= lastindex(text)
        character = text[i]
        if character == '%' && i + 2 <= lastindex(text)
            hex = text[nextind(text, i):nextind(text, nextind(text, i))]
            value = tryparse(UInt8, hex; base = 16)
            if value !== nothing
                push!(bytes, value)
                i = nextind(text, nextind(text, nextind(text, i)))
                continue
            end
        end
        append!(bytes, codeunits(string(character)))
        i = nextind(text, i)
    end
    return String(bytes)
end

function _normalize_uri(uri::AbstractString)
    doc, frag = _split_fragment(uri)
    # Case-normalize scheme and host for the hosts used by the official suite.
    m = match(r"^([A-Za-z][A-Za-z0-9+.-]*)://([^/]*)(.*)$", doc)
    if m !== nothing
        scheme = lowercase(m.captures[1])
        authority = lowercase(m.captures[2])
        doc = scheme * "://" * authority * m.captures[3]
    end
    frag = String(frag)
    return isempty(frag) ? doc : doc * "#" * frag
end

function _pointer_tokens(fragment::AbstractString)
    fragment = _percent_decode(fragment)
    isempty(fragment) && return String[]
    startswith(fragment, "/") || return nothing
    parts = split(fragment[2:end], '/')
    return String[replace(replace(part, "~1" => "/"), "~0" => "~") for part in parts]
end

function _pointer_lookup(doc, fragment::AbstractString)
    tokens = _pointer_tokens(fragment)
    tokens === nothing && return nothing, false
    current = doc
    for token in tokens
        if current isa AbstractDict
            haskey(current, token) || return nothing, false
            current = current[token]
        elseif current isa AbstractVector
            m = match(r"^(0|[1-9][0-9]*)$", token)
            m === nothing && return nothing, false
            index = Base.parse(Int, token) + 1
            1 <= index <= length(current) || return nothing, false
            current = current[index]
        else
            return nothing, false
        end
    end
    return current, true
end

function _plain(value)
    value isa AbstractDict && return Dict{String,Any}(String(k) => _plain(v) for (k, v) in value)
    value isa AbstractVector && return Any[_plain(v) for v in value]
    return value
end

function _escape_token(token::AbstractString)
    return replace(replace(String(token), "~" => "~0"), "/" => "~1")
end

_child(path::AbstractString, token) = string(path, "/", _escape_token(string(token)))

# ---------------------------------------------------------------------------
# Schema indexing and reference resolution.

const SCHEMA_MAP_KEYWORDS = Set([
    "properties", "patternProperties", "dependentSchemas", "dependencies",
    "\$defs", "definitions", "additionalProperties", "additionalItems",
    "propertyNames", "items", "contains", "if", "then", "else", "not",
    "unevaluatedItems", "unevaluatedProperties", "contentSchema",
])
const SCHEMA_SINGLE_KEYWORDS = Set([
    "additionalProperties", "additionalItems", "propertyNames", "items",
    "contains", "if", "then", "else", "not", "unevaluatedItems",
    "unevaluatedProperties", "contentSchema",
])
const SCHEMA_LIST_KEYWORDS = Set(["allOf", "anyOf", "oneOf", "prefixItems"])

function _with_base(base::AbstractString, node)
    node isa AbstractDict || return String(base)
    id = get(node, "\$id", nothing)
    id isa AbstractString || return String(base)
    return _resolve_uri(base, id)
end

function _index_schema!(validator::Validator, node, base::AbstractString)
    node isa AbstractDict || return
    base = (validator.draft === :draft7 && haskey(node, "\$ref")) ? String(base) : _with_base(base, node)
    validator.ids[node] = base
    doc, frag = _split_fragment(base)
    haskey(node, "\$id") && isempty(frag) && (validator.docs[doc] = node)
    if haskey(node, "\$anchor")
        anchor = get(node, "\$anchor", nothing)
        anchor isa AbstractString && (validator.anchors[(doc, anchor)] = node)
    end
    if haskey(node, "\$dynamicAnchor")
        anchor = get(node, "\$dynamicAnchor", nothing)
        if anchor isa AbstractString
            validator.dynamic_anchors[(doc, anchor)] = node
            validator.anchors[(doc, anchor)] = node
            resource = get!(validator.resource_anchors, doc, Dict{String,Any}())
            resource[String(anchor)] = node
        end
    end
    if !isempty(frag)
        validator.anchors[(doc, frag)] = node
    end
    for (key, value) in node
        if key in SCHEMA_SINGLE_KEYWORDS
            _index_schema!(validator, value, base)
        elseif key in SCHEMA_LIST_KEYWORDS
            value isa AbstractVector || continue
            for item in value
                _index_schema!(validator, item, base)
            end
        elseif key in SCHEMA_MAP_KEYWORDS
            if value isa AbstractDict
                if key == "dependencies"
                    for (_, dep) in value
                        dep isa AbstractDict && _index_schema!(validator, dep, base)
                    end
                else
                    for (_, child) in value
                        _index_schema!(validator, child, base)
                    end
                end
            elseif value isa AbstractVector && key == "items"
                for item in value
                    _index_schema!(validator, item, base)
                end
            end
        end
    end
    return nothing
end

function _resolve_ref(validator::Validator, node, reference::AbstractString)
    base = get(validator.ids, node, "")
    full = _resolve_uri(base, reference)
    doc, frag = _split_fragment(full)
    if haskey(validator.docs, doc)
        root = validator.docs[doc]
        if isempty(frag)
            return root, true
        elseif startswith(frag, "/")
            return _pointer_lookup(root, frag)
        else
            target = get(validator.anchors, (doc, _percent_decode(frag)), nothing)
            return target, target !== nothing
        end
    end
    return nothing, false
end

function _resolve_dynamic(validator::Validator, node, reference::AbstractString, dynamic::Vector{String})
    base = get(validator.ids, node, "")
    full = _resolve_uri(base, reference)
    _, frag = _split_fragment(full)
    target, ok = _resolve_ref(validator, node, reference)
    ok || return nothing, false
    decoded = _percent_decode(frag)
    if !isempty(decoded) && !startswith(decoded, "/") &&
       target isa AbstractDict && get(target, "\$dynamicAnchor", nothing) == decoded
        for resource in dynamic
            anchors = get(validator.resource_anchors, resource, nothing)
            anchors === nothing && continue
            haskey(anchors, decoded) && return anchors[decoded], true
        end
    end
    return target, true
end

function _walk_unresolved!(validator::Validator, node, bad::Vector{Any})
    node isa AbstractDict || return
    for key in ("\$ref", "\$dynamicRef")
        reference = get(node, key, nothing)
        reference isa AbstractString || continue
        _, ok = _resolve_ref(validator, node, reference)
        ok || push!(bad, (node, key, reference))
    end
    for (key, value) in node
        if key in SCHEMA_SINGLE_KEYWORDS
            _walk_unresolved!(validator, value, bad)
        elseif key in SCHEMA_LIST_KEYWORDS
            value isa AbstractVector || continue
            for item in value
                _walk_unresolved!(validator, item, bad)
            end
        elseif key in SCHEMA_MAP_KEYWORDS && value isa AbstractDict
            for (_, child) in value
                if key == "dependencies"
                    child isa AbstractDict && _walk_unresolved!(validator, child, bad)
                else
                    _walk_unresolved!(validator, child, bad)
                end
            end
        elseif key == "items" && value isa AbstractVector
            for item in value
                _walk_unresolved!(validator, item, bad)
            end
        end
    end
    return nothing
end

"""
    compile(schema; draft=:draft2020_12, formats=nothing, schemas=Dict(),
            unresolved_refs=:throw, coerce=false) -> Validator

Compile `schema` into a reusable validator. The input is never mutated.

- `schemas` maps absolute document URIs to schemas for remote `\$ref`.
- `unresolved_refs=:throw` fails at compile time; `:reject` turns the offending
  schema location into a node that always fails with keyword
  `"unresolved reference"`.
- `coerce=true` enables [`parse`](@ref) type conversion.
"""
function compile(schema;
                 draft::Symbol = :draft2020_12,
                 formats = nothing,
                 schemas::AbstractDict = Dict{String,Any}(),
                 unresolved_refs::Symbol = :throw,
                 coerce::Bool = false)
    unresolved_refs in (:throw, :reject) ||
        throw(ArgumentError("unresolved_refs must be :throw or :reject"))
    formats !== nothing && !(formats isa AbstractDict) &&
        throw(ArgumentError("formats must be nothing or a name => function dictionary"))
    root = _plain(schema)
    validator = Validator(root, _draft(draft), formats, Dict{String,Any}(), IdDict{Any,String}(),
                          Dict{Tuple{String,String},Any}(), Dict{Tuple{String,String},Any}(),
                          Dict{String,Dict{String,Any}}(), unresolved_refs, coerce)

    for (uri, document) in schemas
        document_copy = _plain(document)
        key = _normalize_uri(String(uri))
        doc_uri, _ = _split_fragment(key)
        validator.docs[doc_uri] = document_copy
        _index_schema!(validator, document_copy, doc_uri)
        document_copy isa AbstractDict && haskey(document_copy, "\$id") && begin
            own = _with_base(doc_uri, document_copy)
            own_doc, _ = _split_fragment(own)
            validator.docs[own_doc] = document_copy
        end
    end

    root_base = ""
    if root isa AbstractDict
        id = get(root, "\$id", nothing)
        id isa AbstractString && (root_base = _with_base("", root))
    end
    root_doc, _ = _split_fragment(root_base)
    validator.docs[root_doc] = root
    _index_schema!(validator, root, root_base)

    bad = Any[]
    _walk_unresolved!(validator, root, bad)
    if !isempty(bad)
        if validator.unresolved_refs === :throw
            (node, key, reference) = first(bad)
            base = get(validator.ids, node, "")
            throw(UnsupportedSchemaError("unresolved \$$(key[2:end]) $(repr(reference)) (base $(repr(base)))"))
        end
        seen = IdDict{Any,Bool}()
        for (node, _, _) in bad
            haskey(seen, node) && continue
            seen[node] = true
            for key in collect(keys(node))
                delete!(node, key)
            end
            # A rejected reference makes this schema fail; mark it explicitly.
            node["__pikit_unresolved__"] = true
        end
    end

    return validator
end

include("builders.jl")
include("evaluate.jl")
include("formats.jl")
include("coerce.jl")
include("strict.jl")

end # module PiSchema
