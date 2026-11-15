@testset "references" begin
    schema = Dict(
        "\$defs" => Dict("point" => Dict(
            "type" => "object",
            "required" => ["x", "y"],
            "properties" => Dict("x" => Dict("type" => "number"),
                                 "y" => Dict("type" => "number")),
        )),
        "type" => "object",
        "properties" => Dict("point" => Dict("\$ref" => "#/\$defs/point")),
    )
    v = compile(schema)
    @test check(v, Dict("point" => Dict("x" => 1, "y" => 2)))
    @test !check(v, Dict("point" => Dict("x" => 1)))
    @test isempty(errors(v, Dict("point" => Dict("x" => 1, "y" => 2))))

    remote = Dict("type" => "integer")
    rv = compile(Dict("properties" => Dict("n" => Dict("\$ref" => "https://example.com/n.json")));
                 schemas = Dict("https://example.com/n.json" => remote))
    @test check(rv, Dict("n" => 1))
    @test !check(rv, Dict("n" => "1"))

    @test_throws UnsupportedSchemaError compile(Dict("\$ref" => "#/\$defs/missing"))
    rejected = compile(Dict("properties" => Dict(
        "ok" => Dict("type" => "string"),
        "bad" => Dict("\$ref" => "#/\$defs/missing"),
    )); unresolved_refs = :reject)
    @test check(rejected, Dict("ok" => "yes"))
    @test !check(rejected, Dict("ok" => "yes", "bad" => 1))
    @test errors(rejected, Dict("bad" => 1))[1].keyword == "unresolved reference"

    anchors = Dict(
        "\$defs" => Dict("named" => Dict("\$anchor" => "thing", "type" => "string")),
        "\$ref" => "#thing",
    )
    av = compile(anchors)
    @test check(av, "x")
    @test !check(av, 1)

    dynamic = Dict(
        "\$id" => "https://example.com/tree",
        "\$dynamicAnchor" => "node",
        "type" => "object",
        "properties" => Dict(
            "data" => true,
            "children" => Dict("type" => "array",
                               "items" => Dict("\$dynamicRef" => "#node")),
        ),
    )
    dv = compile(dynamic)
    @test check(dv, Dict("data" => 1, "children" => Any[Dict("data" => 2)]))
    @test !check(dv, Dict("children" => Any[1]))
end
