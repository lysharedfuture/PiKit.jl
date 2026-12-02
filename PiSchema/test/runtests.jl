using Test
using PiSchema
using JSON

const HERE = @__DIR__

@testset "PiSchema" begin
    include("keywords.jl")
    include("drafts.jl")
    include("refs.jl")
    include("formats.jl")
    include("coerce.jl")
    include("strict.jl")
    include("upstream_1_6_1.jl")
    include("conformance.jl")
end
