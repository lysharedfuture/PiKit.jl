using Test

@testset "naming and schema" begin
    @test create_mcp_tool_name("my-server", "do/thing") == "mcp__my_server__do_thing"
    long = create_mcp_tool_name(repeat("s", 80), repeat("t", 80))
    @test length(long) <= 64
    @test occursin(r"_[0-9a-f]{8}$", long)
    @test create_mcp_tool_name("s", "t"; is_taken=name -> true) != "mcp__s__t"
    @test mcp_namespace("my-server") == "mcp__my_server"
    schema = normalize_mcp_input_schema(Dict("description" => "x"))
    @test schema["type"] == "object"
    @test schema["properties"] == Dict{String,Any}()
    @test schema["description"] == "x"
end
