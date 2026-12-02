# Minimal 1.6.1 builder helpers. The Julia port represents schemas as plain
# dictionaries; these helpers make the upstream builder names available without
# introducing a second schema representation.

"""
    bigint(; kwargs...)

Build a JSON Schema `{type: "bigint"}` node. Keyword arguments are merged into
the schema, for example `bigint(minimum = 0)`.
"""
bigint(; kwargs...) = bigint(Dict{String,Any}(String(k) => v for (k, v) in kwargs))

"""
    bigint(schema::AbstractDict)

Build a bigint schema from an existing schema dictionary.
"""
function bigint(schema::AbstractDict)
    out = Dict{String,Any}(String(k) => _plain(v) for (k, v) in schema)
    out["type"] = "bigint"
    return out
end

"""
    undefined(; kwargs...)

Build a JSON Schema `{type: "undefined"}` node. Julia's `missing` is the value
representing JSON/TypeScript `undefined`.
"""
undefined(; kwargs...) =
    undefined(Dict{String,Any}(String(k) => v for (k, v) in kwargs))

function undefined(schema::AbstractDict)
    out = Dict{String,Any}(String(k) => _plain(v) for (k, v) in schema)
    out["type"] = "undefined"
    return out
end

"""
    unsafe(schema::AbstractDict)

Return a schema whose runtime checks are unchanged. The upstream builder only
changes the static type; Julia has no static schema type, so this is an identity
over a plain schema dictionary.
"""
unsafe(schema::AbstractDict = Dict{String,Any}()) = _plain(schema)

"""
    recursive(id, build)

Build a self-recursive schema. `build` receives a `\$ref` placeholder (a dict
referencing the root) and returns the root schema body. The returned schema has
`\$id = id` and the fields returned by `build`.
"""
function recursive(id::AbstractString, build::Function)
    self = Dict{String,Any}("\$ref" => "#")
    body = build(self)
    body isa AbstractDict || throw(ArgumentError("recursive builder must return a schema dictionary"))
    out = Dict{String,Any}("\$id" => String(id))
    for (key, value) in body
        key == "\$id" && continue
        out[String(key)] = _plain(value)
    end
    return out
end

recursive(build::Function, id::AbstractString) = recursive(id, build)
