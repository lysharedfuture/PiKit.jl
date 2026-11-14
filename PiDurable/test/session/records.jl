@testset "records, ids and fork" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    e1 = append_entry!(s, cid, "message", Dict("n" => 1))
    e2 = append_entry!(s, cid, "message", Dict("n" => 2))
    sub1 = submit!(s, cid, Dict("prompt" => "x"); request_id="req-1")
    sub2 = submit!(s, cid, Dict("prompt" => "x"); request_id="req-1")
    @test sub1 == sub2
    @test length(s.submissions) == 1
    fork = fork_conversation!(s, cid, e1)
    @test conversation(s, fork).parent_conversation == cid
    @test conversation(s, fork).parent_entry == e1
    ids = [e.id for e in conversation_entries(s, fork)]
    @test length(ids) == 1
    @test ids[1] != e1
    @test s.next_id > e2
end
