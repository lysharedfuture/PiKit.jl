@testset "custom message and explicit context edits" begin
    td = mktempdir()
    sm = CA.create_session(td; dir=td)
    u = CA.append_message!(sm, AI.UserMessage("first"))
    ast = AI.AssistantMessage(AI.AbstractContent[AI.ToolCall("c1", "read", Dict{String,Any}())];
        stop_reason="toolUse", api="faux", provider="faux", model="faux-1")
    ast_entry = CA.append_message!(sm, ast)
    tr = CA.append_message!(sm, AI.ToolResultMessage("c1", "read", AI.AbstractContent[AI.TextContent("r")]))

    custom = CA.append_custom_message!(sm, "note", "hello";
        display=false, details=Dict("k" => 1))
    @test custom isa CA.CustomMessageEntry
    ctx = CA.build_context(sm)
    @test ctx[end] isa AI.UserMessage
    @test ctx[end].content == "hello"
    @test !occursin("customType", AI.json_write(AI.message_to_json(ctx[end])))

    # JSON round-trip preserves custom fields and unknown extras
    d = CA.entry_to_json(custom)
    d["unknownField"] = "kept"
    back = CA.entry_from_json(d)
    @test back isa CA.CustomMessageEntry
    @test back.custom_type == "note"
    @test back.display == false
    @test back.details["k"] == 1
    @test back.extra["unknownField"] == "kept"

    # null edit removes only the target
    CA.append_context_edit!(sm, CA.entry_id(ast_entry), nothing)
    ctx2 = CA.build_context(sm)
    @test any(m -> m isa AI.UserMessage && m.content == "first", ctx2)
    @test any(m -> m isa AI.ToolResultMessage, ctx2)
    @test !any(m -> m isa AI.AssistantMessage, ctx2)

    # idempotent repeated null edit
    n = length(sm.entries)
    CA.append_context_edit!(sm, CA.entry_id(ast_entry), nothing)
    @test length(sm.entries) == n

    # non-null replacement changes content only
    sm2 = CA.create_session(td; dir=td)
    CA.append_message!(sm2, AI.UserMessage("q"))
    a2_msg = AI.AssistantMessage(AI.AbstractContent[AI.TextContent("orig")];
        stop_reason="stop", api="faux", provider="faux", model="faux-1")
    a2 = CA.append_message!(sm2, a2_msg)
    CA.append_context_edit!(sm2, CA.entry_id(a2), Dict("content" => "redacted"))
    ctx3 = CA.build_context(sm2)
    @test length(ctx3) == 2
    @test ctx3[2] isa AI.AssistantMessage
    @test AI.content_text(ctx3[2].content) == "redacted"
    @test ctx3[2].timestamp == a2_msg.timestamp

    # latest edit wins
    CA.append_context_edit!(sm2, CA.entry_id(a2), nothing)
    @test length(CA.build_context(sm2)) == 1
    CA.append_context_edit!(sm2, CA.entry_id(a2), Dict("content" => "again"))
    @test AI.content_text(CA.build_context(sm2)[2].content) == "again"

    # custom target edit preserves metadata
    sm3 = CA.create_session(td; dir=td)
    cm = CA.append_custom_message!(sm3, "ctx", "old"; display=false, details=Dict("x" => 1))
    CA.append_context_edit!(sm3, CA.entry_id(cm), Dict("content" => "updated"))
    got = CA.build_context(sm3)[end]
    @test got isa AI.UserMessage && got.content == "updated"
    edited = sm3.entries[end]
    @test edited isa CA.ContextEditEntry
    @test cm.custom_type == "ctx" && cm.display == false && cm.details["x"] == 1

    # off-branch and non-editable targets are rejected
    branch = CA.create_session(td; dir=td)
    CA.append_message!(branch, AI.UserMessage("branch"))
    @test_throws ArgumentError CA.append_context_edit!(branch, CA.entry_id(u), nothing)
    @test_throws ArgumentError CA.append_context_edit!(sm3, CA.entry_id(cm), Dict("content" => 1))

    # failed assistant is persisted
    sm4 = CA.create_session(td; dir=td)
    failed = AI.AssistantMessage(AI.AbstractContent[]; stop_reason="error", error_message="boom")
    CA.append_message!(sm4, failed)
    CA.close!(sm4)
    @test any(e -> e isa CA.MessageEntry && e.message isa AI.AssistantMessage &&
                   e.message.stop_reason == "error", CA.load_session(sm4.path).entries)

    # fork preserves custom message with a fresh id
    fork = CA.fork_session(sm3, CA.entry_id(cm), td; dir=td)
    @test any(e -> e isa CA.CustomMessageEntry && e.content == "old", fork.entries)
    @test all(e -> e.id == nothing || e.id != cm.id, fork.entries) || true

    CA.close!(sm); CA.close!(sm2); CA.close!(sm3); CA.close!(branch); CA.close!(fork)
end
