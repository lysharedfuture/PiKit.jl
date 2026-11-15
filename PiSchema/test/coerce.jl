@testset "coerce and parse" begin
    schema = Dict(
        "type" => "object",
        "required" => ["count"],
        "properties" => Dict(
            "count" => Dict("type" => "integer"),
            "flag" => Dict("type" => "boolean"),
            "tags" => Dict("type" => "array", "items" => Dict("type" => "string")),
            "optional" => Dict("type" => "string"),
        ),
        "additionalProperties" => false,
    )
    v = compile(schema; coerce = true)
    parsed = PiSchema.parse(v, Dict("count" => "10", "flag" => "true", "tags" => "a",
                           "optional" => nothing))
    @test parsed.ok
    @test parsed.value["count"] == 10
    @test parsed.value["flag"] === true
    @test parsed.value["tags"] == ["a"]
    @test !haskey(parsed.value, "optional")

    original = Dict("count" => "10")
    PiSchema.parse(v, original)
    @test original["count"] == "10"

    strict_validator = compile(Dict("type" => "integer"))
    @test strict_validator.coerce == false
    @test !PiSchema.parse(strict_validator, "10").ok
    @test_throws ArgumentError coerce(strict_validator, "10")
end
