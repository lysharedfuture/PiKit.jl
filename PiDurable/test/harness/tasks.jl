@testset "task state machine" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    t = create_task!(s, cid, "test"; restart_limit=1)
    register_handler!(h, "test", (sess, task) -> begin
        task.checkpoint["ok"] = true
        task.state = "done"; task.phase = "terminal"
        save_task!(sess, task)
    end)
    resume!(h)
    @test task(s, t.id).state == "done"
    @test task(s, t.id).checkpoint["ok"] == true

    t2 = create_task!(s, cid, "missing")
    step_task!(s, t2)
    @test t2.state == "failed"
end

@testset "restart limit" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    t = create_task!(s, cid, "stuck"; restart_limit=1)
    register_handler!(h, "stuck", (sess, task) -> nothing)
    s.tasks[t.id].attempts = 1
    resume!(h)
    @test t.state == "failed"
    @test occursin("restart limit", t.error)
end

@testset "generation and deferred" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    final = PiAISDK.AssistantMessage(PiAISDK.AbstractContent[PiAISDK.TextContent("done")];
        stop_reason="stop", api="test", provider="test", model="m")
    t = create_task!(s, cid, "pi.generation", Dict("stream" => () -> final,
        "model" => nothing))
    step_task!(s, t)
    @test t.state == "done"
    @test t.result["content"][1]["text"] == "done"

    handle = PiAISDK.DeferredHandle("p", "m", "a", "h1"; poll_after_ms=1)
    deferred = PiAISDK.AssistantMessage(PiAISDK.AbstractContent[]; stop_reason="deferred",
        api="a", provider="p", model="m", deferred=handle)
    t2 = create_task!(s, cid, "pi.generation", Dict(
        "stream" => () -> deferred,
        "fetch" => (model, h) -> final,
        "model" => nothing))
    step_task!(s, t2)
    @test t2.state == "waiting"
    @test t2.checkpoint["deferred"]["id"] == "h1"
    step_task!(s, t2)
    @test t2.state == "done"
    @test t2.result["content"][1]["text"] == "done"

    t3 = create_task!(s, cid, "pi.generation", Dict("stream" => () -> deferred))
    step_task!(s, t3)
    step_task!(s, t3)
    @test t3.state == "failed"
    @test occursin("does not support deferred", t3.error)
end

@testset "compaction checkpoint and usage" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    calls = Ref(0)
    t = create_task!(s, cid, "pi.compaction", Dict(
        "summarize" => () -> (calls[] += 1; "summary"),
        "details" => Dict("readFiles" => ["a"], "modifiedFiles" => ["b"]),
        "usage" => Dict("input" => 10, "output" => 2)))
    step_task!(s, t)
    @test t.state == "done"
    @test t.result == "summary"
    @test calls[] == 1
    step_task!(s, t)
    @test calls[] == 1
end

@testset "sleep and orphan resume" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    ran = Ref(false)
    register_handler!(h, "later", (sess, task) -> begin
        ran[] = true
        task.state = "done"; task.phase = "terminal"; save_task!(sess, task)
    end)
    t = create_task!(s, cid, "later")
    sleep_task!(s, t, time_millis() + 60_000)
    resume!(h)
    @test !ran[]
    @test task(s, t.id).state == "waiting"

    t2 = create_task!(s, cid, "later")
    PiDurable.save_task!(s, (t2.conversation_id = 999; t2))
    resume!(h)
    @test task(s, t2.id).state == "orphaned"
end

@testset "close does not write terminal outcomes" begin
    h = open_harness(MemoryStorage())
    cid = create_conversation!(h.session)
    t = create_task!(h.session, cid, "missing")
    close!(h)
    @test t.state == "pending"
end
