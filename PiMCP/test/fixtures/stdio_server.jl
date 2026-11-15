using JSON

function send_message(message)
    println(JSON.json(message))
    flush(stdout)
end

while !eof(stdin)
    line = readline(stdin)
    isempty(strip(line)) && continue
    message = JSON.parse(line)
    method = get(message, "method", "")
    id = get(message, "id", nothing)
    if id === nothing
        continue
    end
    if method == "initialize"
        send_message(Dict("jsonrpc" => "2.0", "id" => id, "result" => Dict(
            "protocolVersion" => "2025-06-18",
            "capabilities" => Dict("tools" => Dict()),
            "serverInfo" => Dict("name" => "fixture", "version" => "1.0.0"))))
    elseif method == "tools/list"
        send_message(Dict("jsonrpc" => "2.0", "id" => id, "result" => Dict(
            "tools" => [Dict("name" => "echo", "description" => "echo",
                             "inputSchema" => Dict("type" => "object",
                                                   "properties" => Dict("text" => Dict("type" => "string"))))])))
    elseif method == "tools/call"
        text = get(get(get(message, "params", Dict()), "arguments", Dict()), "text", "")
        send_message(Dict("jsonrpc" => "2.0", "id" => id, "result" => Dict(
            "content" => [Dict("type" => "text", "text" => "echo: $(text)")])))
    elseif method == "ping"
        send_message(Dict("jsonrpc" => "2.0", "id" => id, "result" => Dict()))
    else
        send_message(Dict("jsonrpc" => "2.0", "id" => id,
                          "error" => Dict("code" => -32601, "message" => "Method not found")))
    end
end
