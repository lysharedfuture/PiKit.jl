using Test

@testset "content conversion" begin
    result = Dict{String,Any}(
        "content" => Any[
            Dict("type" => "text", "text" => "hello"),
            Dict("type" => "image", "data" => "abc", "mimeType" => "image/png"),
            Dict("type" => "resource", "resource" => Dict("uri" => "file:///a", "text" => "resource text")),
            Dict("type" => "resource", "resource" => Dict("uri" => "file:///b",
                 "blob" => "AAAA", "mimeType" => "image/jpeg")),
            Dict("type" => "audio", "data" => "x", "mimeType" => "audio/wav"),
            Dict("type" => "resource_link", "name" => "doc", "uri" => "https://example.com"),
        ],
    )
    blocks = to_llm_content(result)
    @test blocks[1].text == "hello"
    @test blocks[2] isa McpImageContent && blocks[2].mime_type == "image/png"
    @test blocks[3].text == "resource text"
    @test blocks[4] isa McpImageContent && blocks[4].data == "AAAA"
    @test occursin("audio", blocks[5].text)
    @test blocks[6].text == "doc: https://example.com"

    structured = to_llm_content(Dict("content" => Any[], "structuredContent" => Dict("a" => 1)))
    @test occursin("\"a\":1", structured[1].text) || occursin("\"a\"", structured[1].text)
end

@testset "output limit" begin
    text = "START" * repeat("x", 30_000) * "END"
    saved = Ref{String}("")
    limited = limit_mcp_content([McpTextContent(text)]; save_output=(data, ext) -> begin
        saved[] = data
        "/tmp/full.txt"
    end)
    @test length(limited.content) == 1
    message = limited.content[1].text
    @test occursin("truncated", message)
    @test occursin("START", message) && occursin("END", message)
    @test length(message) < 21_000
    @test limited.full_output_path == "/tmp/full.txt"
    @test saved[] == text

    small = [McpTextContent("small")]
    @test limit_mcp_content(small).content === small
end
