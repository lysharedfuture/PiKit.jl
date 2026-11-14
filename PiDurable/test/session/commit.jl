@testset "poisoned session rejects writes" begin
    mutable struct FailingStorage <: Storage
        commits::Vector{Dict{String,Any}}
    end
    PiDurable.commit!(s::FailingStorage, seq::Int, writes; deferred::Bool=false) = error("disk full")
    h = open_harness(FailingStorage(Dict{String,Any}[]))
    @test_throws ErrorException PiDurable.create_conversation!(h.session)
    @test h.session.poisoned
    @test_throws DurableError PiDurable.append_entry!(h.session, 1, "message", Dict("x" => 2))
end

@testset "deferred progress commit" begin
    h = open_harness(MemoryStorage())
    s = h.session
    writes = [Dict{String,Any}("kind" => "document", "payload" => Dict{String,Any}(
        "key" => "pi.live|conversation|live", "version" => 1, "value" => Dict("phase" => "x")))]
    commit_deferred!(s, writes)
    @test read_document(s, LIVE_DOC).value["phase"] == "x"
    @test_throws DurableError commit_deferred!(s, [Dict{String,Any}("kind" => "entry",
        "payload" => Dict{String,Any}("id" => 99))])
end
