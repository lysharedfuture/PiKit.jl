using PiTelemetry

@testset "PIKIT_TELEMETRY" begin
    @test PiKit.telemetry_context(Dict{String,String}()) === PiTelemetry.NOOP_TELEMETRY_CONTEXT
    @test PiKit.telemetry_context(Dict("PIKIT_TELEMETRY" => "off")) === PiTelemetry.NOOP_TELEMETRY_CONTEXT
    memory = PiKit.telemetry_context(Dict("PIKIT_TELEMETRY" => "memory"))
    @test memory isa PiTelemetry.InMemoryTelemetryContext
    PiTelemetry.close!(memory)
    @test_throws ArgumentError PiKit.telemetry_context(Dict("PIKIT_TELEMETRY" => "bogus"))
end
