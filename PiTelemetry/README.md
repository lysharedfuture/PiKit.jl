# PiTelemetry.jl

Upstream baseline: `pi-telemetry 1.6.1`; package version `0.3.0`.

Vendor-neutral telemetry contracts: explicit span contexts, a no-op default, a
process-local in-memory implementation, metrics, propagation, span links,
serializable schemas, and `render_trace`. No exporter and no file backend.

## Position in the stack

`PiAISDK` depends on this package directly and records `pi.ai.request` /
`pi.ai.poll` spans. Telemetry is opt-in; the default context records nothing.

## Upstream mapping

`@earendil-works/pi-telemetry` (`packages/telemetry`). Persistent trace storage
(SQLite) remains an external adapter.

## Install

```julia
using Pkg
Pkg.add("PiTelemetry")
```

## Example

```julia
using PiTelemetry

context = InMemoryTelemetryContext()
start_span(context, "work", parent -> start_span(parent, "child", _ -> nothing))
println(render_trace(get_trace(context, find_traces(context)[1].trace_id).spans))
close!(context)
```

## Documentation

<https://lysharedfuture.github.io/PiKit.jl/dev/telemetry/>
