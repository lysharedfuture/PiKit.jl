using Test
using JSON

@testset "pipe transport" begin
    input = Base.BufferStream()
    output = Base.BufferStream()
    server = @async begin
        while !eof(input)
            line = readline(input)
            isempty(strip(line)) && continue
            message = JSON.parse(line)
            id = get(message, "id", nothing)
            id === nothing && continue
            method = get(message, "method", "")
            result = method == "initialize" ? Dict("protocolVersion" => "2025-11-25",
                "capabilities" => Dict(), "serverInfo" => Dict("name" => "pipe", "version" => "1")) :
                method == "tools/list" ? Dict("tools" => Any[]) :
                method == "resources/list" ? Dict("resources" => Any[]) :
                method == "prompts/list" ? Dict("prompts" => Any[]) : Dict()
            write(output, JSON.json(Dict("jsonrpc" => "2.0", "id" => id, "result" => result)), "\n")
            flush(output)
        end
    end
    transport = PipeTransport(input, output; on_close=() -> close(input))
    client = McpClient()
    connect!(client, transport)
    @test server_info(client)["name"] == "pipe"
    @test isempty(list_tools(client))
    @test isempty(list_resources(client))
    @test isempty(list_prompts(client))
    close!(client)
    @test transport.closed
end
