const LOG_TAG = "pikit_telemetry"

"""
    telemetry_context(env = ENV) -> PiTelemetry.TelemetryContext

Resolve the application's telemetry backend from `PIKIT_TELEMETRY`:

- unset or `off`: [`PiTelemetry.NOOP_TELEMETRY_CONTEXT`](@ref) (no records);
- `memory`: a process-local `PiTelemetry.InMemoryTelemetryContext`;
- anything else: `ArgumentError`.

The caller owns the context and should `PiTelemetry.close!` a memory context
when it is done.
"""
function telemetry_context(env = ENV)
    value = lowercase(strip(get(env, "PIKIT_TELEMETRY", "off")))
    value == "off" && return PiTelemetry.NOOP_TELEMETRY_CONTEXT
    value == "memory" && return PiTelemetry.InMemoryTelemetryContext()
    throw(ArgumentError("unknown PIKIT_TELEMETRY=$(repr(value)); use off or memory"))
end
