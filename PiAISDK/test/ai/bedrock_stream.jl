# The provider file is wired into the module by PiAISDK.jl; including it here
# keeps this test runnable while that registration is being landed.
if !isdefined(AI, :stream_bedrock)
    Base.include(AI, normpath(joinpath(@__DIR__, "..", "..", "src", "providers", "bedrock.jl")))
end

function _bedrock_test_be16!(io::IO, value::UInt16)
    write(io, UInt8((value >> 8) & 0xff))
    write(io, UInt8(value & 0xff))
    return nothing
end

function _bedrock_test_be32!(io::IO, value::UInt32)
    for shift in (24, 16, 8, 0)
        write(io, UInt8((value >> shift) & 0xff))
    end
    return nothing
end

"""Build one AWS event-stream frame with the headers Bedrock uses."""
function _bedrock_test_frame(event_type::AbstractString, payload;
                        message_type::AbstractString="event",
                        exception_type=nothing,
                        corrupt_crc::Bool=false,
                        corrupt_prelude_crc::Bool=false)
    headers = Dict{String,Any}(
        ":event-type" => String(event_type),
        ":content-type" => "application/json",
        ":message-type" => String(message_type),
    )
    exception_type === nothing || (headers[":exception-type"] = String(exception_type))
    hio = IOBuffer()
    for name in sort!(collect(keys(headers)))
        write(hio, UInt8(length(name)))
        write(hio, codeunits(name))
        write(hio, UInt8(7))  # string header value
        value = codeunits(String(headers[name]))
        _bedrock_test_be16!(hio, UInt16(length(value)))
        write(hio, value)
    end
    header_bytes = take!(hio)
    payload_text = payload isa AbstractString ? String(payload) : AI.json_write(payload)
    payload_bytes = Vector{UInt8}(codeunits(payload_text))
    total = 12 + length(header_bytes) + length(payload_bytes) + 4

    prelude = IOBuffer()
    _bedrock_test_be32!(prelude, UInt32(total))
    _bedrock_test_be32!(prelude, UInt32(length(header_bytes)))
    prelude8 = take!(prelude)
    prelude_crc = AI._crc32_ieee(prelude8)
    corrupt_prelude_crc && (prelude_crc ⊻= UInt32(1))
    prelude_out = IOBuffer()
    write(prelude_out, prelude8)
    _bedrock_test_be32!(prelude_out, prelude_crc)

    message = vcat(take!(prelude_out), header_bytes, payload_bytes)
    message_crc = AI._crc32_ieee(message)
    corrupt_crc && (message_crc ⊻= UInt32(1))
    out = IOBuffer()
    write(out, message)
    _bedrock_test_be32!(out, message_crc)
    return take!(out)
end

_bedrock_test_frames(frames::Vector{Vector{UInt8}}) = String(vcat(frames...))

@testset "bedrock event stream" begin
    binary_headers = Pair{String,String}["content-type" => "application/vnd.amazon.eventstream"]
    model_for(port) = AI.Model("anthropic.claude-test", "Claude Test", "bedrock-converse-stream",
        "amazon-bedrock", "http://127.0.0.1:$(port)";
        max_tokens=1024, cost=AI.ModelCost(3.0, 15.0, 0.3, 3.75),
        compat=Dict{String,Any}("region" => "us-east-1", "supportsCache" => true))
    creds = Dict{String,String}("AWS_ACCESS_KEY_ID" => "AKID",
                                "AWS_SECRET_ACCESS_KEY" => "SECRET")
    context = AI.LLMContext(AI.AbstractMessage[AI.SystemMessage("rules"), AI.UserMessage("hi")])

    @testset "text deltas, stop, and usage" begin
        frames = [
            _bedrock_test_frame("messageStart", Dict("role" => "assistant")),
            _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "Hel"))),
            _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "lo"))),
            _bedrock_test_frame("contentBlockStop", Dict("contentBlockIndex" => 0)),
            _bedrock_test_frame("messageStop", Dict("stopReason" => "end_turn")),
            _bedrock_test_frame("metadata", Dict("usage" => Dict(
                "inputTokens" => 10, "outputTokens" => 5, "totalTokens" => 15,
                "cacheReadInputTokens" => 2, "cacheWriteInputTokens" => 3,
                "cacheDetails" => Any[Dict("ttl" => "1h", "inputTokens" => 3)]))),
        ]
        mock = start_mock_server(body=_bedrock_test_frames(frames), headers=binary_headers)
        try
            stream = AI.stream_bedrock(model_for(mock.port), context,
                AI.StreamOptions(env=creds, max_retries=0))
            events = collect(stream)
            @test events[1] isa AI.StartEvent
            starts = filter(e -> e isa AI.TextStartEvent, events)
            deltas = filter(e -> e isa AI.TextDeltaEvent, events)
            @test length(starts) == 1
            @test [e.delta for e in deltas] == ["Hel", "lo"]
            @test any(e -> e isa AI.TextEndEvent, events)
            @test events[end] isa AI.DoneEvent
            @test events[end].reason == "stop"
            message = events[end].message
            @test length(message.content) == 1
            @test message.content[1] isa AI.TextContent
            @test message.content[1].text == "Hello"
            @test message.usage.input == 10
            @test message.usage.output == 5
            @test message.usage.cache_read == 2
            @test message.usage.cache_write == 3
            @test message.usage.cache_write_1h == 3
            @test message.usage.total_tokens == 15
            @test message.usage.cost.total > 0
            @test mock.requests[1].target ==
                  "/model/anthropic.claude-test/converse-stream"
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "tool call blocks" begin
        frames = [
            _bedrock_test_frame("contentBlockStart", Dict(
                "contentBlockIndex" => 1,
                "start" => Dict("toolUse" => Dict(
                    "toolUseId" => "tu1", "name" => "read")))),
            _bedrock_test_frame("contentBlockDelta", Dict(
                "contentBlockIndex" => 1,
                "delta" => Dict("toolUse" => Dict("input" => "{\"path\":")))),
            _bedrock_test_frame("contentBlockDelta", Dict(
                "contentBlockIndex" => 1,
                "delta" => Dict("toolUse" => Dict("input" => "\"a.txt\"}")))),
            _bedrock_test_frame("contentBlockStop", Dict("contentBlockIndex" => 1)),
            _bedrock_test_frame("messageStop", Dict("stopReason" => "tool_use")),
        ]
        mock = start_mock_server(body=_bedrock_test_frames(frames), headers=binary_headers)
        try
            events = collect(AI.stream_bedrock(model_for(mock.port), context,
                AI.StreamOptions(env=creds, max_retries=0)))
            @test any(e -> e isa AI.ToolCallStartEvent, events)
            @test any(e -> e isa AI.ToolCallDeltaEvent, events)
            @test events[end] isa AI.DoneEvent
            @test events[end].reason == "toolUse"
            call = events[end].message.content[1]
            @test call isa AI.ToolCall
            @test call.id == "tu1"
            @test call.name == "read"
            @test call.arguments["path"] == "a.txt"
            @test call.arguments_error === nothing
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "chunk event wrappers" begin
        frames = [
            _bedrock_test_frame("chunk", Dict("contentBlockDelta" => Dict(
                "contentBlockIndex" => 0, "delta" => Dict("text" => "Wrapped")))),
            _bedrock_test_frame("chunk", Dict(
                "contentBlockIndex" => 0, "delta" => Dict("text" => " plain"))),
            _bedrock_test_frame("messageStop", Dict("stopReason" => "end_turn")),
        ]
        mock = start_mock_server(body=_bedrock_test_frames(frames), headers=binary_headers)
        try
            events = collect(AI.stream_bedrock(model_for(mock.port), context,
                AI.StreamOptions(env=creds, max_retries=0)))
            deltas = [e.delta for e in events if e isa AI.TextDeltaEvent]
            @test deltas == ["Wrapped", " plain"]
            @test events[end] isa AI.DoneEvent
            @test events[end].message.content[1].text == "Wrapped plain"
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "corrupt frame CRC terminates the stream" begin
        frames = [
            _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "before"))),
            _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "bad"));
                corrupt_crc=true),
            _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "after"))),
        ]
        mock = start_mock_server(body=_bedrock_test_frames(frames), headers=binary_headers,
                                 responses=[(status=200, headers=binary_headers,
                                             body=_bedrock_test_frames(frames))])
        try
            events = collect(AI.stream_bedrock(model_for(mock.port), context,
                AI.StreamOptions(env=creds, max_retries=2)))
            @test events[end] isa AI.ErrorEvent
            @test occursin("CRC", events[end].error.error_message)
            @test occursin("frame", lowercase(events[end].error.error_message))
            @test events[end].error.stop_reason == "error"
            deltas = [e.delta for e in events if e isa AI.TextDeltaEvent]
            @test deltas == ["before"]
            @test length(mock.requests) == 1  # never retries a started stream
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "prelude CRC and truncated frames terminate the stream" begin
        for (name, frame) in (
            ("prelude", _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "x"));
                corrupt_prelude_crc=true)),
            ("truncated", _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "x")))[1:end - 3]),
        )
            mock = start_mock_server(body=String(frame), headers=binary_headers)
            try
                events = collect(AI.stream_bedrock(model_for(mock.port), context,
                    AI.StreamOptions(env=creds, max_retries=0)))
                @test events[end] isa AI.ErrorEvent
                @test occursin(name == "prelude" ? "prelude CRC" : "truncated",
                               events[end].error.error_message)
            finally
                stop_mock_server!(mock)
            end
        end
    end

    @testset "exception frames terminate the stream" begin
        frames = [
            _bedrock_test_frame("throttlingException", Dict("message" => "Rate exceeded");
                           message_type="exception", exception_type="throttlingException"),
            _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "ignored"))),
        ]
        mock = start_mock_server(body=_bedrock_test_frames(frames), headers=binary_headers)
        try
            events = collect(AI.stream_bedrock(model_for(mock.port), context,
                AI.StreamOptions(env=creds, max_retries=0)))
            @test events[end] isa AI.ErrorEvent
            @test occursin("Rate exceeded", events[end].error.error_message)
            @test isempty(filter(e -> e isa AI.TextDeltaEvent, events))
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "retries transient HTTP errors before the first event" begin
        frames = [
            _bedrock_test_frame("contentBlockDelta",
                Dict("contentBlockIndex" => 0, "delta" => Dict("text" => "ok"))),
            _bedrock_test_frame("messageStop", Dict("stopReason" => "end_turn")),
        ]
        mock = start_mock_server(responses=[
            (status=503, headers=binary_headers, body="busy"),
            (status=200, headers=binary_headers, body=_bedrock_test_frames(frames)),
        ])
        try
            events = collect(AI.stream_bedrock(model_for(mock.port), context,
                AI.StreamOptions(env=creds, max_retries=1, max_retry_delay_ms=10)))
            @test events[end] isa AI.DoneEvent
            @test events[end].message.content[1].text == "ok"
            @test length(mock.requests) == 2
        finally
            stop_mock_server!(mock)
        end
    end

    @testset "aborted signal ends the stream as aborted" begin
        mock = start_mock_server(body="", headers=binary_headers)
        try
            token = AI.AbortToken()
            AI.abort!(token)
            events = collect(AI.stream_bedrock(model_for(mock.port), context,
                AI.StreamOptions(env=creds, signal=token, max_retries=0)))
            @test events[end] isa AI.ErrorEvent
            @test events[end].reason == "aborted"
            @test events[end].error.stop_reason == "aborted"
        finally
            stop_mock_server!(mock)
        end
    end
end
