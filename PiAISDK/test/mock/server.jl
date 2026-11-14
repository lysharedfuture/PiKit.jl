using HTTP

mutable struct MockServer
    server::Any
    port::Int
    requests::Vector{Any}
    responses::Vector{Any}
    index::Int
    status::Int
    headers::Vector{Pair{String,String}}
    body::String
end

"""
    start_mock_server(; status=200, headers, body, responses=nothing)

Start a local HTTP server used by provider tests. Requests are recorded in
`mock.requests` as `(payload, headers, target)` named tuples.

Without `responses`, every request gets the same `status`/`headers`/`body`.
With `responses`, each entry is served in order (the last entry repeats); an
entry is a named tuple such as `(status=200, headers=[...], body=sse)`.
"""
function start_mock_server(; status=200, headers=Pair{String,String}[
        "content-type" => "text/event-stream"], body="", responses=nothing)
    port = 28_000 + rand(0:2_000)
    scripted = responses === nothing ? Any[] : Any[responses...]
    mock = MockServer(nothing, port, Any[], scripted, 0, status, headers, body)
    handler = function (req)
        payload = try
            raw = req.body
            raw isa AbstractVector{UInt8} ? String(copy(raw)) : String(read(raw))
        catch err
            ""
        end
        push!(mock.requests, (payload=payload, headers=req.headers, target=req.target))
        if isempty(mock.responses)
            return HTTP.Response(mock.status, mock.headers, mock.body)
        end
        mock.index += 1
        entry = mock.responses[min(mock.index, length(mock.responses))]
        s = haskey(entry, :status) ? entry.status : 200
        h = haskey(entry, :headers) ? entry.headers : Pair{String,String}[
            "content-type" => "text/event-stream"]
        b = haskey(entry, :body) ? entry.body : ""
        return HTTP.Response(s, h, b)
    end
    mock.server = HTTP.serve!(handler, "127.0.0.1", port)
    sleep(0.2)
    return mock
end

function stop_mock_server!(mock)
    try
        close(mock.server)
    catch
    end
    return nothing
end

function request_json(mock::MockServer, i::Int=length(mock.requests))
    return AI.json_parse(mock.requests[i].payload)
end

function sse_body(chunks::Vector{String})
    return join(["data: " * c for c in chunks], "\n\n") * "\n\n"
end
