@testset "durable CLI options" begin
    @test_throws PiKit.CLIError PiKit.parse_cli(["--durable-store"])
    @test_throws PiKit.CLIError PiKit.parse_cli(["--durable-read-only"])
    @test_throws PiKit.CLIError PiKit.parse_cli(["--durable-fsync"])
    o = PiKit.parse_cli(["--durable-store", "/tmp/x", "--durable-read-only", "--durable-fsync"])
    @test o.durable_store == "/tmp/x"
    @test o.durable_read_only
    @test o.durable_fsync
end

@testset "durable read-only rejects work" begin
    dir = mktempdir()
    store = joinpath(dir, "store")
    seed = PiKit.PiDurable.open_harness(store)
    PiKit.PiDurable.close!(seed)
    opts = PiKit.parse_cli(["--model", "faux/faux-1", "--durable-store", store,
                            "--durable-read-only", "-p", "hi"])
    session = PiKit.build_runtime(opts)
    try
        @test session.durable_read_only
        @test_throws ArgumentError PiKit.CodingAgent.prompt!(session, "hi")
    finally
        session.durable === nothing || PiKit.PiDurable.close!(session.durable)
        PiKit.CodingAgent.close!(session)
    end
end
