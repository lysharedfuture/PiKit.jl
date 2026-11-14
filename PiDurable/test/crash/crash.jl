@testset "crash before marker publishes nothing" begin
    dir = mktempdir()
    script = """
    using PiDurable
    h = open_harness(ARGS[1])
    cid = create_conversation!(h.session)
    append_entry!(h.session, cid, "message", Dict("n" => 1))
    close!(h)
    """
    cmd = setenv(`$(Base.julia_cmd()) --startup-file=no --project=$(dirname(dirname(@__DIR__))) -e $script $dir`,
                 "PIKIT_DURABLE_CRASH_POINT" => "before_marker")
    proc = run(pipeline(cmd; stdout=devnull, stderr=devnull); wait=false)
    wait(proc)
    @test proc.exitcode == 137
    h = open_harness(dir)
    @test length(h.session.entries) == 0
    close!(h)

    # with the hook disabled the same write becomes visible
    cmd2 = setenv(`$(Base.julia_cmd()) --startup-file=no --project=$(dirname(dirname(@__DIR__))) -e $script $dir`,
                  "PIKIT_DURABLE_CRASH_POINT" => "")
    run(pipeline(cmd2; stdout=devnull, stderr=devnull))
    h2 = open_harness(dir)
    @test length(h2.session.entries) == 1
    close!(h2)
end

@testset "deferred progress is lost safely" begin
    dir = mktempdir()
    script = """
    using PiDurable
    h = open_harness(ARGS[1])
    writes = [Dict{String,Any}("kind" => "document", "payload" => Dict{String,Any}(
        "key" => "pi.live|conversation|live", "version" => 1, "value" => Dict("phase" => "visible")))]
    commit_deferred!(h.session, writes)
    close!(h)
    """
    cmd = setenv(`$(Base.julia_cmd()) --startup-file=no --project=$(dirname(dirname(@__DIR__))) -e $script $dir`,
                 "PIKIT_DURABLE_CRASH_POINT" => "deferred_visible")
    proc = run(pipeline(cmd; stdout=devnull, stderr=devnull); wait=false)
    wait(proc)
    @test proc.exitcode == 137
    h = open_harness(dir)
    @test read_document(h.session, LIVE_DOC).version == 0
    close!(h)
end
