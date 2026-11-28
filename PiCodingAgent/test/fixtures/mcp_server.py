import json
import sys

def send(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()

def result_for(message):
    method = message.get("method", "")
    params = message.get("params") or {}
    if method == "initialize":
        return {
            "protocolVersion": "2025-06-18",
            "capabilities": {"tools": {}, "resources": {}, "prompts": {}},
            "serverInfo": {"name": "echo", "version": "1"},
        }
    if method == "tools/list":
        return {"tools": [{
            "name": "echo",
            "description": "echo text",
            "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}},
        }]}
    if method == "tools/call":
        text = (params.get("arguments") or {}).get("text", "")
        return {"content": [{"type": "text", "text": "echo: " + text}]}
    if method == "resources/list":
        return {"resources": [{"uri": "file:///a.txt", "name": "a", "mimeType": "text/plain"}]}
    if method == "resources/templates/list":
        return {"resourceTemplates": [{"uriTemplate": "file:///{name}", "name": "file"}]}
    if method == "resources/read":
        return {"contents": [{"uri": params.get("uri", ""), "text": "resource body",
                              "mimeType": "text/plain"}]}
    if method == "prompts/list":
        return {"prompts": [{"name": "greet", "description": "greeting",
                             "arguments": [{"name": "input"}]}]}
    if method == "prompts/get":
        return {"messages": [{"role": "user", "content": {"type": "text", "text": "hello prompt"}}]}
    return {}

for line in sys.stdin:
    if not line.strip():
        continue
    message = json.loads(line)
    request_id = message.get("id")
    if request_id is None:
        continue
    send({"jsonrpc": "2.0", "id": request_id, "result": result_for(message)})
