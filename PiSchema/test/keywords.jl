@testset "core keywords" begin
    v = compile(Dict("type" => "object",
                     "required" => ["path"],
                     "properties" => Dict("path" => Dict("type" => "string")),
                     "additionalProperties" => false))
    @test check(v, Dict("path" => "a.jl"))
    @test !check(v, Dict())
    @test !check(v, Dict("path" => 1))
    @test !check(v, Dict("path" => "a", "extra" => true))
    errs = errors(v, Dict("extra" => true, "path" => "a"))
    @test length(errs) == 1
    @test errs[1].path == "/extra"
    @test errs[1].keyword == "additionalProperties"

    enum = compile(Dict("enum" => Any[1, "a", nothing]))
    @test check(enum, 1.0)
    @test !check(enum, true)
    @test check(enum, nothing)

    numeric = compile(Dict("type" => "number", "minimum" => 0, "exclusiveMaximum" => 1,
                           "multipleOf" => 0.1))
    @test check(numeric, 0.3)
    @test !check(numeric, 1)
    @test !check(numeric, -0.1)

    strings = compile(Dict("type" => "string", "minLength" => 2, "maxLength" => 4,
                           "pattern" => "^a"))
    @test check(strings, "abc")
    @test !check(strings, "a")
    @test !check(strings, "bc")

    arrays = compile(Dict("type" => "array", "minItems" => 1, "uniqueItems" => true,
                          "items" => Dict("type" => "integer")))
    @test check(arrays, [1, 2])
    @test !check(arrays, [1, 1])
    @test !check(arrays, ["1"])

    combinators = compile(Dict("anyOf" => Any[Dict("type" => "string"),
                                              Dict("type" => "integer")]))
    @test check(combinators, "a")
    @test check(combinators, 1)
    @test !check(combinators, true)

    one = compile(Dict("oneOf" => Any[Dict("type" => "number"),
                                      Dict("type" => "integer")]))
    @test check(one, 1.5)
    @test !check(one, 1)

    conditional = compile(Dict("if" => Dict("properties" => Dict("kind" => Dict("const" => "a"))),
                               "then" => Dict("required" => ["a"]),
                               "else" => Dict("required" => ["b"])))
    @test check(conditional, Dict("kind" => "a", "a" => 1))
    @test !check(conditional, Dict("kind" => "a"))
    @test check(conditional, Dict("kind" => "b", "b" => 1))
end
