@testset "document transactions" begin
    h = open_harness(MemoryStorage())
    s = h.session
    @test read_document(s, AGENT_DOC).version == 0
    tx = transaction(s)
    write(tx, AGENT_DOC, Dict("name" => "a"))
    @test read(tx, AGENT_DOC).value["name"] == "a"
    commit!(tx)
    @test read_document(s, AGENT_DOC).value["name"] == "a"

    # version mismatch is refused
    tx2 = transaction(s)
    write(tx2, AGENT_DOC, Dict("name" => "b"))
    write_document!(s, AGENT_DOC, Dict("name" => "c"))
    @test_throws DurableError commit!(tx2)
    @test read_document(s, AGENT_DOC).value["name"] == "c"
end
