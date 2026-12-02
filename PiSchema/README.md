# PiSchema.jl

Upstream baseline: `pi-schema 1.6.1`; package version `0.3.0`.

JSON Schema validation compiled into reusable validators. No `eval`, no runtime
dependencies: drafts 2020-12 and 7, `$ref`/`$anchor`/`$dynamicRef`, `unevaluated*`,
formats, coercion, and the strict provider subset used by tool schemas.

## Position in the stack

`PiAISDK` depends on this package for tool-argument validation; it does not
depend on any other PiKit package.

## Upstream mapping

`@earendil-works/pi-schema` (`packages/schema`). Differences (IDNA/IRI and some
URI/regex corner cases) are recorded in the package's conformance known-failure
list.

## Install

```julia
using Pkg
Pkg.add("PiSchema")
```

## Example

```julia
using PiSchema

validator = compile(Dict(
    "type" => "object",
    "required" => ["path"],
    "properties" => Dict("path" => Dict("type" => "string")),
    "additionalProperties" => false,
))
check(validator, Dict("path" => "README.md"))   # true
errors(validator, Dict("path" => 1))            # ValidationError("/path", ...)
```

## Documentation

<https://lysharedfuture.github.io/PiKit.jl/dev/schema/>
