@testset "jsonl storage" begin
    dir = mktempdir()
    h = open_harness(dir)
    cid = create_conversation!(h.session)
    eid = append_entry!(h.session, cid, "message", Dict("text" => "hello"))
    close!(h)

    h2 = open_harness(dir)
    @test haskey(h2.session.conversations, cid)
    @test h2.session.entries[eid].data["text"] == "hello"
    @test h2.session.seq >= 1
    close!(h2)

    # torn final line is truncated on open
    path = joinpath(dir, "main.jsonl")
    open(path, "a") do io
        write(io, "{\"format\":1,\"type\":\"commit\",\"seq\":")
    end
    h3 = open_harness(dir)
    @test length(h3.session.entries) == 1
    close!(h3)
    @test endswith(read(path, String), "\n")

    # malformed complete line fails open and does not rewrite
    bad = mktempdir()
    write(joinpath(bad, "main.jsonl"), "{\"format\":1,\"type\":\"commit\",\"seq\":1,\"writes\":[]}\nnot json\n")
    before = read(joinpath(bad, "main.jsonl"))
    @test_throws StoreCorruptError open_harness(bad)
    @test read(joinpath(bad, "main.jsonl")) == before
end

@testset "memory storage conformance" begin
    h = open_harness(MemoryStorage())
    cid = create_conversation!(h.session)
    append_entry!(h.session, cid, "message", Dict("x" => 1))
    @test length(conversation_entries(h.session, cid)) == 1
    close!(h)
end
