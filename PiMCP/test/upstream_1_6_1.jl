using Base64

@testset "upstream 1.6.1 MCP additions" begin
    @test mcp_server_summary("first\nsecond", "instructions") == "first"
    @test mcp_server_summary(nothing, "  instructions\nmore") == "instructions"
    @test mcp_server_summary(nothing, nothing) == ""

    schema = create_mcp_result_schema(Dict(
        "type" => "object",
        "\$defs" => Dict("Item" => Dict("type" => "string")),
        "properties" => Dict("item" => Dict("\$ref" => "#/\$defs/Item")),
    ))
    @test schema["properties"]["content"]["type"] == "array"
    structured = schema["properties"]["structuredContent"]
    @test structured["properties"]["item"]["\$ref"] ==
          "#/properties/structuredContent/\$defs/Item"

    saved = String[]
    text = String(codeunits("hello"))
    result = Dict(
        "content" => Any[
            Dict("type" => "text", "text" => "hello"),
            Dict("type" => "resource_link", "uri" => "file:///a.txt",
                 "name" => "a", "mimeType" => "text/plain", "size" => 12),
            Dict("type" => "resource", "resource" => Dict(
                "uri" => "file:///a.txt", "mimeType" => "text/plain", "text" => "embedded")),
            Dict("type" => "resource", "resource" => Dict(
                "uri" => "file:///a.bin", "mimeType" => "application/octet-stream",
                "blob" => base64encode("bytes"))),
        ],
    )
    blocks = to_mcp_model_content("srv", result;
        save_output = (data, ext) -> (push!(saved, ext); "/tmp/out" * ext),
        read_resource_tool = "read_mcp_resource")
    joined = join((b.text for b in blocks if b isa McpTextContent), "\n")
    @test occursin("hello", joined)
    @test occursin("read_mcp_resource", joined)
    @test occursin("embedded", joined)
    @test occursin("saved to /tmp/out.bin", joined)
    @test saved == [".bin"]
end
