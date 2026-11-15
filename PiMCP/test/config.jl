using Test

@testset "server config validation" begin
    stdio = validate_server_config("fs", Dict("command" => "npx", "args" => ["-y", "server"],
                                              "env" => Dict("A" => "B"), "cwd" => ".",
                                              "foo" => "bar"))
    @test stdio.kind == :stdio
    @test stdio.config["foo"] == "bar"
    @test is_valid(stdio)

    http = validate_server_config("docs", Dict("url" => "https://example.com/mcp",
                                               "headers" => Dict("Authorization" => "Bearer x"),
                                               "oauth" => Dict("clientId" => "abc")))
    @test http.kind == :http

    @test validate_server_config("bad name", Dict("command" => "x")).kind == :invalid
    @test validate_server_config("x", Dict("args" => [])).kind == :invalid
    @test validate_server_config("x", Dict("command" => "x", "args" => [1])).kind == :invalid
    @test validate_server_config("x", Dict("url" => "ftp://x")).kind == :invalid
    @test validate_server_config("x", Dict("type" => "sse", "url" => "http://x")).kind == :invalid
    @test validate_server_config("x", Dict("command" => "x", "timeout" => 0)).kind == :invalid
    @test validate_server_config("x", Dict("command" => "x", "oauth" => Dict())).kind == :stdio

    cimd = Dict("url" => "https://example.com/mcp",
                "oauth" => Dict("clientRegistration" => "cimd"))
    @test validate_server_config("x", cimd).kind == :invalid
    checked = validate_server_config("x", cimd; options=Dict(:check_metadata_document_callback => _ -> nothing))
    @test checked.kind == :http
end
