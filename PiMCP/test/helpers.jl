using Test
using JSON
using Logging

import PiMCP

mutable struct ScriptedTransport <: PiMCP.AbstractTransport
    events::PiMCP.TransportEvents
    handler::Function
    start_count::Int
    closed::Bool
end
ScriptedTransport(handler) = ScriptedTransport(PiMCP.TransportEvents(), handler, 0, false)

function PiMCP.start!(t::ScriptedTransport)
    t.start_count += 1
    return t
end
function PiMCP.send!(t::ScriptedTransport, message; options=PiMCP.SendOptions())
    t.handler(t, message)
    return nothing
end
function PiMCP.close!(t::ScriptedTransport)
    t.closed || PiMCP.emit_close!(t)
    t.closed = true
    return nothing
end

reply(t::ScriptedTransport, id, result) =
    PiMCP.emit_message!(t, PiMCP.rpc_result(id, result))
fail(t::ScriptedTransport, id, code, message; data=nothing) =
    PiMCP.emit_message!(t, PiMCP.rpc_error(id, code, message, data))
