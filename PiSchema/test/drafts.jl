@testset "drafts" begin
    tuple7 = compile(Dict("type" => "array",
                          "items" => Any[Dict("type" => "string"), Dict("type" => "integer")],
                          "additionalItems" => false); draft = :draft7)
    @test check(tuple7, ["a", 1])
    @test !check(tuple7, ["a", 1, true])

    prefix = compile(Dict("type" => "array",
                          "prefixItems" => Any[Dict("type" => "string")],
                          "items" => false))
    @test check(prefix, ["a"])
    @test !check(prefix, ["a", 1])

    dependencies = compile(Dict("dependencies" => Dict("a" => ["b"])); draft = :draft7)
    @test check(dependencies, Dict("a" => 1, "b" => 2))
    @test !check(dependencies, Dict("a" => 1))

    dependent = compile(Dict("dependentRequired" => Dict("a" => ["b"])))
    @test !check(dependent, Dict("a" => 1))
    @test check(dependent, Dict("b" => 1))

    unevaluated = compile(Dict(
        "allOf" => Any[Dict("properties" => Dict("a" => Dict("type" => "string")))],
        "unevaluatedProperties" => false,
    ))
    @test check(unevaluated, Dict("a" => "x"))
    @test !check(unevaluated, Dict("a" => "x", "b" => 1))

    unevaluated_items = compile(Dict(
        "prefixItems" => Any[Dict("type" => "integer")],
        "contains" => Dict("type" => "string"),
        "unevaluatedItems" => false,
    ))
    @test check(unevaluated_items, [1, "x"])
    @test !check(unevaluated_items, [1, 2])
end
