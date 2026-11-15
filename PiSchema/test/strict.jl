@testset "strict conversion" begin
    schema = Dict(
        "type" => "object",
        "properties" => Dict(
            "a" => Dict("type" => "string"),
            "b" => Dict("anyOf" => Any[Dict("type" => "string"), Dict("type" => "null")]),
        ),
    )
    strict = make_strict_json_schema(schema)
    @test strict["additionalProperties"] === false
    @test sort(strict["required"]) == ["a", "b"]
    @test strict["properties"]["a"]["anyOf"][2] == Dict("type" => "null")
    @test haskey(schema, "required") == false  # input untouched

    @test_throws UnsupportedSchemaError make_strict_json_schema(
        Dict("type" => "object", "properties" => Dict("x" => Dict("oneOf" => Any[true]))))
    @test_throws UnsupportedSchemaError make_strict_json_schema(
        Dict("type" => "array", "items" => Dict("type" => "string")))
    @test_throws UnsupportedSchemaError make_strict_json_schema(true)

    provider = make_strict_json_schema(
        Dict("type" => "object", "properties" => Dict("x" => Dict("type" => "string")));
        is_unsupported_keyword = (key, value) -> false)
    @test provider isa Dict
    @test_throws UnsupportedSchemaError make_strict_json_schema(
        Dict("type" => "object", "custom" => 1,
             "properties" => Dict("x" => Dict("type" => "string")));
        is_unsupported_keyword = (key, value) -> key == "custom")
end
