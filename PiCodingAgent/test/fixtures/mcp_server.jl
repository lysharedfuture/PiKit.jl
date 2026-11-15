using JSON

send(message) = (println(JSON.json(message)); flush(stdout))

while !eof(stdin)
    line = readline(stdin)
    isempty(strip(line)) && continue
    message = JSON.parse(line)
    method = get(message, "method", "")
    id = get(message, "id", nothing)
    id === nothing && continue
    result = if method == "initialize"
        Dict("protocolVersion" => "2025-06-18", "capabilities" => Dict("tools" => Dict(),
             "resources" => Dict(), "prompts" => Dict()),
             "serverInfo" => Dict("name" => "echo", "version" => "1"))
    elseif method == "tools/list"
        Dict("tools" => [Dict("name" => "echo", "description" => "echo text",
            "inputSchema" => Dict("type" => "object",
                "properties" => Dict("text" => Dict("type" => "string"))))])
    elseif method == "tools/call"
        params = get(message, "params", Dict())
        text = get(get(params, "arguments", Dict()), "text", "")
        Dict("content" => [Dict("type" => "text", "text" => "echo: $(text)")])
    elseif method == "resources/list"
        Dict("resources" => [Dict("uri" => "file:///a.txt", "name" => "a", "mimeType" => "text/plain")])
    elseif method == "resources/templates/list"
        Dict("resourceTemplates" => [Dict("uriTemplate" => "file:///{name}", "name" => "file")])
    elseif method == "resources/read"
        Dict("contents" => [Dict("uri" => get(get(message, "params", Dict()), "uri", ""),
                                 "text" => "resource body", "mimeType" => "text/plain")])
    elseif method == "prompts/list"
        Dict("prompts" => [Dict("name" => "greet", "description" => "greeting",
                                "arguments" => [Dict("name" => "input")])])
    elseif method == "prompts/get"
        Dict("messages" => [Dict("role" => "user", "content" => Dict("type" => "text",
                                                                   "text" => "hello prompt"))])
    else
        Dict()
    end
    send(Dict("jsonrpc" => "2.0", "id" => id, "result" => result))
end
