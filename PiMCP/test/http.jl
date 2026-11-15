using Test
using HTTP
using Sockets
using JSON

@testset "streamable http transport" begin
    port = let s = listen(ip"127.0.0.1", 0); p = getsockname(s)[2]; close(s); p end
    seen = String[]
    handler = function (req)
        if req.method == "GET"
            return HTTP.Response(405, "no stream")
        end
        body = JSON.parse(String(req.body))
        method = get(body, "method", "")
        push!(seen, method)
        if method == "initialize"
            return HTTP.Response(200,
                ["Content-Type" => "application/json", "Mcp-Session-Id" => "sess-1"],
                JSON.json(Dict("jsonrpc" => "2.0", "id" => body["id"],
                    "result" => Dict("protocolVersion" => "2025-11-25",
                        "capabilities" => Dict("tools" => Dict()),
                        "serverInfo" => Dict("name" => "http-fixture", "version" => "1"))))) 
        elseif method == "tools/list"
            @test HTTP.header(req, "Mcp-Session-Id") == "sess-1"
            return HTTP.Response(200, ["Content-Type" => "application/json"],
                JSON.json(Dict("jsonrpc" => "2.0", "id" => body["id"],
                    "result" => Dict("tools" => [Dict("name" => "t",
                        "inputSchema" => Dict("type" => "object"))])))) 
        elseif method == "notifications/initialized"
            return HTTP.Response(202)
        end
        return HTTP.Response(200, ["Content-Type" => "application/json"],
            JSON.json(Dict("jsonrpc" => "2.0", "id" => body["id"], "result" => Dict())))
    end
    server = HTTP.serve!(handler, "127.0.0.1", port; verbose=false)
    try
        sleep(0.2)
        transport = StreamableHttpTransport(url="http://127.0.0.1:$(port)/mcp", get_stream=false)
        client = McpClient()
        connect!(client, transport)
        @test transport.session_id == "sess-1"
        @test server_info(client)["name"] == "http-fixture"
        tools = list_tools(client)
        @test tools[1]["name"] == "t"
        @test "initialize" in seen && "tools/list" in seen
        close!(client)
    finally
        close(server)
    end
end

@testset "HTTP GET stream resumes with Last-Event-ID" begin
    port = let s = listen(ip"127.0.0.1", 0); p = getsockname(s)[2]; close(s); p end
    get_count = Ref(0)
    last_event = Ref("")
    messages = Any[]
    handler = function (req)
        if req.method == "GET"
            get_count[] += 1
            last_event[] = HTTP.header(req, "Last-Event-ID")
            body = "id: evt-$(get_count[])\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/test\",\"params\":{}}\n\n"
            return HTTP.Response(200, ["Content-Type" => "text/event-stream", "Connection" => "close"], body)
        end
        return HTTP.Response(405)
    end
    server = HTTP.serve!(handler, "127.0.0.1", port; verbose=false)
    try
        sleep(0.2)
        transport = StreamableHttpTransport(url="http://127.0.0.1:$(port)/mcp")
        PiMCP.on_message(transport, m -> push!(messages, m))
        PiMCP.start!(transport)
        deadline = time() + 5
        while last_event[] != "evt-1" && time() < deadline
            sleep(0.05)
        end
        @test last_event[] == "evt-1"
        @test !isempty(messages)
        close!(transport)
    finally
        close(server)
    end
end
