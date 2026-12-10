@testset "format-1 fixture" begin
    fixture = joinpath(@__DIR__, "..", "fixtures", "format1")
    dir = mktempdir()
    cp(fixture, dir; force=true)
    # Pkg installs package files read-only; the fixture is opened for append.
    chmod(joinpath(dir, "main.jsonl"), 0o600)
    h = open_harness(dir)
    @test haskey(h.session.conversations, 2)
    @test h.session.entries[3].data["content"] == "from fixture"
    @test read_document(h.session, AGENT_DOC).value["name"] == "fixture"
    eid = append_entry!(h.session, 2, "message", Dict("role" => "assistant", "content" => "ok"))
    @test eid > 3
    close!(h)
end
