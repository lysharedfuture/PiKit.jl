using Test

@testset "resources and prompts" begin
    transport = ScriptedTransport() do t, message
        method = String(message["method"])
        if method == "initialize"
            reply(t, message["id"], Dict("protocolVersion" => "2025-11-25",
                "capabilities" => Dict("resources" => Dict(), "prompts" => Dict()),
                "serverInfo" => Dict("name" => "x", "version" => "1")))
        elseif method == "resources/list"
            cursor = get(get(message, "params", Dict()), "cursor", nothing)
            if cursor === nothing
                reply(t, message["id"], Dict("resources" => [Dict("uri" => "a")], "nextCursor" => "p2"))
            else
                reply(t, message["id"], Dict("resources" => [Dict("uri" => "b")]))
            end
        elseif method == "resources/templates/list"
            reply(t, message["id"], Dict("resourceTemplates" => [Dict("uriTemplate" => "a/{x}")]))
        elseif method == "resources/read"
            reply(t, message["id"], Dict("contents" => [Dict("uri" => "a", "blob" => "AAAA",
                                                            "mimeType" => "image/png")]))
        elseif method == "prompts/list"
            reply(t, message["id"], Dict("prompts" => [Dict("name" => "review",
                                                            "description" => "Review")]))
        elseif method == "prompts/get"
            reply(t, message["id"], Dict("messages" => [Dict("role" => "user",
                "content" => Dict("type" => "text", "text" => "review body"))]))
        end
    end
    client = McpClient()
    connect!(client, transport)
    @test [r["uri"] for r in list_resources(client)] == ["a", "b"]
    @test list_resource_templates(client)[1]["uriTemplate"] == "a/{x}"
    read = read_resource(client, "a")
    @test read["contents"][1]["blob"] == "AAAA"
    @test [p["name"] for p in list_prompts(client)] == ["review"]
    prompt = get_prompt(client, "review"; arguments=Dict("input" => "x"))
    @test prompt["messages"][1]["content"]["text"] == "review body"
    close!(client)
end
