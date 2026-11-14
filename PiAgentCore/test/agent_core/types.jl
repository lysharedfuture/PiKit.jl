
@testset "tool durable metadata" begin
    t = AC.Tool("read", "read", Dict{String,Any}(), args -> AC.ToolResult("ok"))
    @test t.replay == :never
    @test t.output_schema === nothing
    safe = AC.Tool("find", "find", Dict{String,Any}(), args -> AC.ToolResult("ok");
                   replay=:safe, output_schema=Dict("type" => "object"))
    decl = AC.to_tool_declaration(safe)
    @test !haskey(decl.parameters, "replay")
    @test !haskey(decl.parameters, "output_schema")
    @test_throws ArgumentError AC.Tool("x", "x", Dict{String,Any}(), args -> nothing; replay=:bad)
end
