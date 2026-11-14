@testset "tool replay" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    calls = Ref(0)
    t = create_task!(s, cid, "pi.tool", Dict("tool" => "read", "args" => Dict("p" => 1)))
    execute_tool_task!(s, t; execute=args -> (calls[] += 1; Dict("value" => "ok")))
    @test t.state == "done"
    @test calls[] == 1

    # committed result is reused
    execute_tool_task!(s, t; execute=args -> (calls[] += 1; Dict("value" => "again")))
    @test calls[] == 1
    @test t.result["value"] == "ok"

    # never + unknown intent does not rerun
    t2 = create_task!(s, cid, "pi.tool", Dict("tool" => "write", "args" => Dict("p" => 1)))
    t2.intent = Dict("tool" => "write", "args" => Dict("p" => 1), "replay" => "never")
    t2.checkpoint = Dict{String,Any}()
    execute_tool_task!(s, t2; execute=args -> (calls[] += 1; Dict("value" => "bad")))
    @test t2.state == "failed"
    @test calls[] == 1
    @test occursin("outcome is unknown", t2.error)
end

@testset "safe tool replays; Tool object executes" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    calls = Ref(0)
    tool = PiAgentCore.Tool("read", "read", Dict{String,Any}(),
        (id, args, signal, update) -> (calls[] += 1;
            PiAgentCore.ToolResult("data"; details=Dict("n" => calls[]))); replay=:safe)
    register_tool!(h, tool)
    t = create_task!(s, cid, "pi.tool", Dict("tool" => "read", "args" => Dict{String,Any}()))
    execute_tool_task!(s, t)
    @test t.state == "done"
    @test calls[] == 1
    @test t.result["content"][1]["text"] == "data"

    t2 = create_task!(s, cid, "pi.tool", Dict("tool" => "read", "args" => Dict{String,Any}()))
    t2.state = "running"; t2.phase = "running"
    save_task!(s, t2)
    execute_tool_task!(s, t2)
    @test t2.state == "done"
    @test calls[] == 2
end

@testset "tool arguments are validated" begin
    h = open_harness(MemoryStorage())
    s = h.session
    cid = create_conversation!(s)
    schema = Dict{String,Any}("type" => "object", "required" => ["path"],
        "properties" => Dict("path" => Dict("type" => "string")))
    register_tool!(h, PiAgentCore.Tool("read", "read", schema,
        (id, args, sig, up) -> PiAgentCore.ToolResult("ok")))
    t = create_task!(s, cid, "pi.tool", Dict("tool" => "read", "args" => Dict{String,Any}()))
    execute_tool_task!(s, t)
    @test t.state == "failed"
    @test occursin("invalid tool arguments", t.error)
end
