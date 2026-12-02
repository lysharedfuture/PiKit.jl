@testset "upstream 1.6.1 schema additions" begin
    @testset "bigint" begin
        v = compile(bigint())
        @test check(v, BigInt(3))
        @test !check(v, 3)
        cv = compile(bigint(); coerce = true)
        parsed = PiSchema.parse(cv, "42")
        @test parsed.ok
        @test parsed.value == BigInt(42)
        @test PiSchema.parse(cv, 42).value == BigInt(42)
    end

    @testset "undefined" begin
        v = compile(undefined())
        @test check(v, missing)
        @test !check(v, nothing)
        @test !check(v, "undefined")

        object = compile(Dict(
            "type" => "object",
            "required" => ["path"],
            "properties" => Dict(
                "path" => Dict("type" => "string"),
                "offset" => undefined(),
            ),
            "additionalProperties" => false,
        ))
        @test check(object, Dict("path" => "a.ts", "offset" => missing))
        @test check(object, Dict("path" => "a.ts"))
        @test !check(object, Dict("path" => "a.ts", "offset" => 1))
        @test !check(object, Dict("path" => missing))

        cv = compile(Dict(
            "type" => "object",
            "properties" => Dict("optional" => undefined()),
        ); coerce = true)
        converted = PiSchema.parse(cv, Dict("optional" => "undefined")).value
        @test !haskey(converted, "optional")
    end

    @testset "unsafe, recursive, validate, equal" begin
        original = Dict("type" => "string")
        @test unsafe(original) == original
        @test unsafe(original) !== original

        tree = recursive("tree.json") do self
            Dict(
                "type" => "object",
                "required" => ["name"],
                "properties" => Dict(
                    "name" => Dict("type" => "string"),
                    "children" => Dict("type" => "array", "items" => self),
                ),
                "additionalProperties" => false,
            )
        end
        tv = compile(tree)
        @test check(tv, Dict("name" => "root",
                             "children" => Any[Dict("name" => "leaf")]))
        @test !check(tv, Dict("name" => "root",
                              "children" => Any[Dict("name" => 1)]))

        integer = compile(Dict("type" => "integer"); coerce = true)
        result = validate(integer, "10")
        @test !result.ok
        @test result.value == "10"
        @test result.errors[1].keyword == "type"
        @test equal(Dict("a" => Any[1, missing]), Dict("a" => Any[1, missing]))
        @test !equal(Dict("a" => 1), Dict("a" => 1.0, "b" => 2))
    end

    @testset "non-finite numbers and relative \$id refs" begin
        number = compile(Dict("type" => "number"))
        @test !check(number, NaN)
        @test !check(number, Inf)
        @test !check(number, -Inf)

        relative = compile(Dict(
            "\$id" => "schemas/tool.json",
            "\$defs" => Dict("item" => Dict("type" => "string")),
            "type" => "object",
            "properties" => Dict("item" => Dict("\$ref" => "#/\$defs/item")),
        ))
        @test check(relative, Dict("item" => "ok"))
        @test !check(relative, Dict("item" => 1))
    end
end
