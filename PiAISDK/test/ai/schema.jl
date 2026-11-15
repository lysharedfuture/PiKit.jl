@testset "schema validation" begin
    schema = Dict{String,Any}(
        "type" => "object",
        "properties" => Dict{String,Any}(
            "path" => Dict{String,Any}("type" => "string", "minLength" => 1),
            "n" => Dict{String,Any}("type" => "integer", "minimum" => 1),
            "kind" => Dict{String,Any}("enum" => ["a", "b"]),
            "any" => Dict{String,Any}("anyOf" => Any[Dict("type" => "string"), Dict("type" => "number")]),
        ),
        "required" => ["path"],
        "additionalProperties" => false,
    )
    @test AI.validate_arguments("t", schema, Dict{String,Any}("path" => "x", "n" => 2))["path"] == "x"
    @test_throws ArgumentError AI.validate_arguments("t", schema, Dict{String,Any}("path" => "x", "kind" => "c"))
    @test_throws ArgumentError AI.validate_arguments("t", schema, Dict{String,Any}("path" => "x", "n" => 0))
    @test_throws ArgumentError AI.validate_arguments("t", schema, Dict{String,Any}("path" => ""))
    @test_throws ArgumentError AI.validate_arguments("t", schema, Dict{String,Any}("path" => "x", "extra" => 1))
    @test_throws ArgumentError AI.validate_arguments("t", schema, Dict{String,Any}("path" => "x", "any" => true))
    err = try
        AI.validate_arguments("mytool", Dict{String,Any}("type" => "object", "required" => ["p"]), Dict{String,Any}())
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("mytool", err.msg) && occursin("p", err.msg)

    ref_schema = Dict{String,Any}(
        "type" => "object",
        "properties" => Dict{String,Any}("point" => Dict{String,Any}("\$ref" => "#/\$defs/point")),
        "\$defs" => Dict{String,Any}("point" => Dict{String,Any}(
            "type" => "object", "required" => ["x"],
            "properties" => Dict{String,Any}("x" => Dict{String,Any}("type" => "integer")))),
    )
    @test AI.validate_arguments("refs", ref_schema,
        Dict{String,Any}("point" => Dict{String,Any}("x" => "3")))["point"]["x"] == 3
    @test_throws ArgumentError AI.validate_arguments("refs", ref_schema,
        Dict{String,Any}("point" => Dict{String,Any}("x" => "no")))

    dotted = try
        AI.validate_arguments("items", Dict{String,Any}(
            "type" => "object",
            "properties" => Dict{String,Any}("items" => Dict{String,Any}(
                "type" => "array",
                "items" => Dict{String,Any}("type" => "object",
                    "required" => ["name"],
                    "properties" => Dict{String,Any}("name" => Dict{String,Any}("type" => "string")))))),
            Dict{String,Any}("items" => Any[Dict{String,Any}()]))
    catch e
        e
    end
    @test dotted isa ArgumentError && occursin("items.0.name", dotted.msg)
end
