import SHA

const LOG_TAG = "ai_provider_bedrock"

# ---------------------------------------------------------------------------
# CRC32 (IEEE) and AWS event-stream framing
# ---------------------------------------------------------------------------

const _CRC32_IEEE_TABLE = let table = Vector{UInt32}(undef, 256)
    poly = UInt32(0xEDB88320)
    for i in 0:255
        c = UInt32(i)
        for _ in 1:8
            c = (c & UInt32(1)) != 0 ? (poly ⊻ (c >> 1)) : (c >> 1)
        end
        table[i + 1] = c
    end
    table
end

"""
    _crc32_ieee(data) -> UInt32

CRC32 checksum with the IEEE 802.3 polynomial, used by AWS event-stream
preludes and messages.
"""
function _crc32_ieee(data)
    crc = typemax(UInt32)
    for byte in data
        crc = _CRC32_IEEE_TABLE[Int((crc ⊻ UInt32(byte)) & 0xff) + 1] ⊻ (crc >> 8)
    end
    return crc ⊻ typemax(UInt32)
end

struct _BedrockFrameError <: Exception
    msg::String
end
Base.showerror(io::IO, err::_BedrockFrameError) =
    print(io, "bedrock event-stream frame error: ", err.msg)

function _bedrock_be16(bytes::AbstractVector{UInt8}, i::Int)
    return (UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])
end

function _bedrock_be32(bytes::AbstractVector{UInt8}, i::Int)
    return (UInt32(bytes[i]) << 24) | (UInt32(bytes[i + 1]) << 16) |
           (UInt32(bytes[i + 2]) << 8) | UInt32(bytes[i + 3])
end

function _bedrock_read_exact(io, n::Int)
    buf = Vector{UInt8}()
    sizehint!(buf, n)
    while length(buf) < n
        chunk = read(io, n - length(buf))
        isempty(chunk) && break
        append!(buf, chunk)
    end
    return buf
end

function _bedrock_header_value(bytes::AbstractVector{UInt8}, i::Int, typ::Int)
    n = length(bytes)
    if typ == 0
        return true, i
    elseif typ == 1
        return false, i
    elseif typ == 2
        i <= n || throw(_BedrockFrameError("truncated boolean/byte header value"))
        return Int8(bytes[i]), i + 1
    elseif typ == 3
        i + 1 <= n || throw(_BedrockFrameError("truncated short header value"))
        return Int16(_bedrock_be16(bytes, i)), i + 2
    elseif typ == 4
        i + 3 <= n || throw(_BedrockFrameError("truncated integer header value"))
        return Int32(_bedrock_be32(bytes, i)), i + 4
    elseif typ == 5
        i + 7 <= n || throw(_BedrockFrameError("truncated long header value"))
        v = (UInt64(_bedrock_be32(bytes, i)) << 32) | UInt64(_bedrock_be32(bytes, i + 4))
        return Int64(v), i + 8
    elseif typ == 6 || typ == 7
        i + 1 <= n || throw(_BedrockFrameError("truncated header value length"))
        len = Int(_bedrock_be16(bytes, i))
        start = i + 2
        start + len - 1 <= n || throw(_BedrockFrameError("truncated header value"))
        raw = bytes[start:start + len - 1]
        return typ == 7 ? String(raw) : raw, start + len
    elseif typ == 8
        i + 7 <= n || throw(_BedrockFrameError("truncated timestamp header value"))
        v = (UInt64(_bedrock_be32(bytes, i)) << 32) | UInt64(_bedrock_be32(bytes, i + 4))
        return Int64(v), i + 8
    elseif typ == 9
        i + 15 <= n || throw(_BedrockFrameError("truncated uuid header value"))
        return String(bytes[i:i + 15]), i + 16
    end
    throw(_BedrockFrameError("unknown header value type $(typ)"))
end

function _bedrock_parse_headers(bytes::AbstractVector{UInt8})
    headers = Dict{String,Any}()
    i = 1
    n = length(bytes)
    while i <= n
        name_len = Int(bytes[i])
        i += 1
        i + name_len - 1 <= n || throw(_BedrockFrameError("truncated header name"))
        name = String(bytes[i:i + name_len - 1])
        i += name_len
        i <= n || throw(_BedrockFrameError("truncated header type"))
        typ = Int(bytes[i])
        i += 1
        value, i = _bedrock_header_value(bytes, i, typ)
        headers[name] = value
    end
    return headers
end

"""
    _read_bedrock_frame(io) -> (headers, payload)

Read one AWS event-stream message. Validates the prelude CRC (first 8 bytes),
the declared total length, and the message CRC over the whole frame minus the
trailing checksum. Throws `_BedrockFrameError` on mismatch or
truncation.
"""
function _read_bedrock_frame(io)
    prelude = _bedrock_read_exact(io, 12)
    length(prelude) == 12 || throw(_BedrockFrameError("truncated prelude"))
    total = Int(_bedrock_be32(prelude, 1))
    headers_len = Int(_bedrock_be32(prelude, 5))
    prelude_crc = _bedrock_be32(prelude, 9)
    _crc32_ieee(prelude[1:8]) == prelude_crc ||
        throw(_BedrockFrameError("prelude CRC mismatch"))
    (total >= 16 && headers_len <= total - 16) ||
        throw(_BedrockFrameError("invalid frame length"))
    rest = _bedrock_read_exact(io, total - 12)
    length(rest) == total - 12 || throw(_BedrockFrameError("truncated frame"))
    body = rest[1:end - 4]
    message_crc = _bedrock_be32(rest, length(rest) - 3)
    _crc32_ieee(vcat(prelude, body)) == message_crc ||
        throw(_BedrockFrameError("message CRC mismatch"))
    headers = _bedrock_parse_headers(body[1:headers_len])
    return headers, String(body[headers_len + 1:end])
end

const _BEDROCK_EVENT_KINDS = ("messageStart", "contentBlockStart", "contentBlockDelta",
                              "contentBlockStop", "messageStop", "metadata")

function _bedrock_event_kind(headers, payload)
    event_type = get(headers, ":event-type", nothing)
    event_type = event_type === nothing ? "" : String(event_type)
    if event_type in _BEDROCK_EVENT_KINDS
        return event_type, payload
    end
    if payload isa AbstractDict
        for kind in _BEDROCK_EVENT_KINDS
            value = get(payload, kind, nothing)
            value isa AbstractDict && return kind, value
        end
        # Generic `chunk` events may carry the event payload without a union wrapper.
        if event_type == "chunk" || isempty(event_type)
            haskey(payload, "delta") && return "contentBlockDelta", payload
            haskey(payload, "start") && return "contentBlockStart", payload
            haskey(payload, "stopReason") && return "messageStop", payload
            haskey(payload, "usage") && return "metadata", payload
            haskey(payload, "contentBlockIndex") && return "contentBlockStop", payload
            haskey(payload, "role") && return "messageStart", payload
        end
    end
    return event_type, payload
end

# ---------------------------------------------------------------------------
# SigV4
# ---------------------------------------------------------------------------

function _bedrock_amz_date(t::Dates.DateTime)
    return string(lpad(Dates.year(t), 4, '0'), lpad(Dates.month(t), 2, '0'),
                  lpad(Dates.day(t), 2, '0'), 'T', lpad(Dates.hour(t), 2, '0'),
                  lpad(Dates.minute(t), 2, '0'), lpad(Dates.second(t), 2, '0'), 'Z')
end

function _bedrock_host_header(uri)
    host = String(uri.host)
    port = String(uri.port)
    isempty(port) && return host
    default_port = uri.scheme == "https" ? "443" : "80"
    return port == default_port ? host : host * ":" * port
end

function _bedrock_canonical_query_string(query::AbstractString)
    isempty(query) && return ""
    parts = String[]
    for part in split(query, '&')
        isempty(part) || push!(parts, String(part))
    end
    sort!(parts)
    return join(parts, "&")
end

"""
    _sigv4_canonical_request(method, url, payload; region, service, session_token, timestamp)

Build the AWS SigV4 canonical request and the derived components used by the
string-to-sign. `payload` is hashed byte-for-byte.
"""
function _sigv4_canonical_request(method::AbstractString, url::AbstractString,
                                  payload::AbstractString;
                                  region::AbstractString, service::AbstractString="bedrock",
                                  session_token::Union{Nothing,AbstractString}=nothing,
                                  timestamp::Dates.DateTime=Dates.now(UTC))
    uri = HTTP.URI(String(url))
    amz_date = _bedrock_amz_date(timestamp)
    values = Dict{String,String}("host" => _bedrock_host_header(uri), "x-amz-date" => amz_date)
    if session_token !== nothing && !isempty(session_token)
        values["x-amz-security-token"] = String(session_token)
    end
    names = sort!(collect(keys(values)))
    canonical_headers = join([name * ":" * strip(values[name]) * "\n" for name in names])
    signed_headers = join(names, ";")
    path = isempty(uri.path) ? "/" : String(uri.path)
    payload_hash = bytes2hex(SHA.sha256(codeunits(String(payload))))
    request = String(method) * "\n" * path * "\n" *
              _bedrock_canonical_query_string(uri.query) * "\n" *
              canonical_headers * "\n" * signed_headers * "\n" * payload_hash
    return (request=request, signed_headers=signed_headers, amz_date=amz_date,
            date_stamp=amz_date[1:8])
end

"""
    _sigv4_authorization(method, url, payload; access_key, secret_key, session_token, region, service, timestamp)

Return the headers that authenticate a SigV4 request: `authorization`,
`x-amz-date`, and `x-amz-security-token` when a session token is present.
"""
function _sigv4_authorization(method::AbstractString, url::AbstractString,
                              payload::AbstractString;
                              access_key::AbstractString, secret_key::AbstractString,
                              session_token::Union{Nothing,AbstractString}=nothing,
                              region::AbstractString, service::AbstractString="bedrock",
                              timestamp::Dates.DateTime=Dates.now(UTC))
    canonical = _sigv4_canonical_request(method, url, payload; region=region, service=service,
                                         session_token=session_token, timestamp=timestamp)
    scope = canonical.date_stamp * "/" * region * "/" * service * "/aws4_request"
    string_to_sign = "AWS4-HMAC-SHA256\n" * canonical.amz_date * "\n" * scope * "\n" *
                     bytes2hex(SHA.sha256(canonical.request))
    key = Vector{UInt8}(codeunits("AWS4" * String(secret_key)))
    k_date = SHA.hmac_sha256(key, canonical.date_stamp)
    k_region = SHA.hmac_sha256(k_date, String(region))
    k_service = SHA.hmac_sha256(k_region, String(service))
    k_signing = SHA.hmac_sha256(k_service, "aws4_request")
    signature = bytes2hex(SHA.hmac_sha256(k_signing, string_to_sign))
    authorization = "AWS4-HMAC-SHA256 Credential=" * String(access_key) * "/" * scope *
                    ", SignedHeaders=" * canonical.signed_headers * ", Signature=" * signature
    headers = Dict{String,String}("authorization" => authorization,
                                  "x-amz-date" => canonical.amz_date)
    if session_token !== nothing && !isempty(session_token)
        headers["x-amz-security-token"] = String(session_token)
    end
    return headers
end

# ---------------------------------------------------------------------------
# Endpoint, region, and credentials
# ---------------------------------------------------------------------------

"""
    bedrock_endpoint(model) -> String

Endpoint from `model.base_url`, falling back to `compat["bedrockEndpoint"]`.
Returns an empty string when neither is configured.
"""
function bedrock_endpoint(model::Model)
    base = strip(String(model.base_url))
    isempty(base) || return base
    compat = get(model.compat, "bedrockEndpoint", nothing)
    compat isa AbstractString || return ""
    return strip(String(compat))
end

function _bedrock_converse_url(endpoint::AbstractString, model_id::AbstractString)
    return rstrip(String(endpoint), '/') * "/model/" * String(model_id) * "/converse-stream"
end

function _bedrock_standard_endpoint(endpoint::AbstractString)
    isempty(endpoint) && return false
    uri = try
        HTTP.URI(String(endpoint))
    catch err
        @debug "invalid bedrock endpoint URL" _group=LOG_TAG endpoint=endpoint exception=(err, catch_backtrace())
        return false
    end
    return occursin(r"^bedrock-runtime(?:-fips)?\.[a-z0-9-]+\.amazonaws\.com(?:\.cn)?$",
                    lowercase(uri.host))
end

function _bedrock_region_from_endpoint(endpoint::AbstractString)
    isempty(endpoint) && return nothing
    uri = try
        HTTP.URI(String(endpoint))
    catch err
        @debug "invalid bedrock endpoint URL" _group=LOG_TAG endpoint=endpoint exception=(err, catch_backtrace())
        return nothing
    end
    m = match(r"^bedrock-runtime(?:-fips)?\.([a-z0-9-]+)\.amazonaws\.com(?:\.cn)?$",
              lowercase(uri.host))
    return m === nothing ? nothing : String(m.captures[1])
end

function _bedrock_env_value(opts::StreamOptions, names)
    for name in names
        value = get(opts.env, name, nothing)
        value isa AbstractString && !isempty(strip(value)) && return strip(String(value))
        value = get(ENV, name, nothing)
        value isa AbstractString && !isempty(strip(value)) && return strip(String(value))
    end
    return nothing
end

"""
    bedrock_region(model, opts, endpoint) -> String

Region precedence: `compat["region"]`, `AWS_REGION`/`AWS_DEFAULT_REGION` from
`opts.env` or `ENV`, the region in a standard Bedrock runtime URL, then
`"us-east-1"`.
"""
function bedrock_region(model::Model, opts::StreamOptions, endpoint::AbstractString)
    configured = get(model.compat, "region", nothing)
    configured isa AbstractString && !isempty(strip(configured)) && return strip(String(configured))
    from_env = _bedrock_env_value(opts, ["AWS_REGION", "AWS_DEFAULT_REGION"])
    from_env === nothing || return from_env
    from_url = _bedrock_region_from_endpoint(endpoint)
    from_url === nothing || return from_url
    return "us-east-1"
end

struct BedrockCredentials
    access_key::String
    secret_key::String
    session_token::Union{Nothing,String}
end

function _aws_credentials_file_values(profile::AbstractString)
    path = joinpath(homedir(), ".aws", "credentials")
    ispath(path) || return nothing
    values = Dict{String,String}()
    current = ""
    try
        for raw in eachline(path)
            line = strip(raw)
            (isempty(line) || startswith(line, "#") || startswith(line, ";")) && continue
            if startswith(line, "[") && endswith(line, "]")
                current = strip(line[2:end - 1])
                continue
            end
            current == profile || continue
            eq = findfirst('=', line)
            eq === nothing && continue
            key = lowercase(strip(line[1:prevind(line, eq)]))
            value = strip(line[nextind(line, eq):end])
            values[key] = value
        end
    catch err
        @debug "failed to read AWS shared credentials" _group=LOG_TAG path=path exception=(err, catch_backtrace())
        return nothing
    end
    access_key = get(values, "aws_access_key_id", nothing)
    secret_key = get(values, "aws_secret_access_key", nothing)
    (access_key === nothing || secret_key === nothing) && return nothing
    return BedrockCredentials(access_key, secret_key, get(values, "aws_session_token", nothing))
end

"""
    bedrock_credentials(opts) -> Union{BedrockCredentials,Nothing}

Resolve explicit `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`/
`AWS_SESSION_TOKEN` (from `opts.env` or `ENV`), else the profile selected by
`AWS_PROFILE` (default `default`) from `~/.aws/credentials`.
"""
function bedrock_credentials(opts::StreamOptions)
    access_key = _bedrock_env_value(opts, ["AWS_ACCESS_KEY_ID"])
    secret_key = _bedrock_env_value(opts, ["AWS_SECRET_ACCESS_KEY"])
    if access_key !== nothing && secret_key !== nothing
        return BedrockCredentials(access_key, secret_key,
                                  _bedrock_env_value(opts, ["AWS_SESSION_TOKEN"]))
    end
    profile = something(_bedrock_env_value(opts, ["AWS_PROFILE"]), "default")
    return _aws_credentials_file_values(profile)
end

function _bedrock_bearer_token(opts::StreamOptions)
    token = _bedrock_env_value(opts, ["AWS_BEARER_TOKEN_BEDROCK"])
    token === nothing || return token
    key = opts.api_key
    key isa AbstractString && !isempty(strip(key)) && return strip(String(key))
    return nothing
end

"""
    bedrock_skip_auth(endpoint, opts) -> Bool

`AWS_BEDROCK_SKIP_AUTH=1` disables authentication only for custom endpoints;
standard `bedrock-runtime.<region>.amazonaws.com` endpoints always sign.
"""
function bedrock_skip_auth(endpoint::AbstractString, opts::StreamOptions)
    _bedrock_env_value(opts, ["AWS_BEDROCK_SKIP_AUTH"]) == "1" || return false
    return !_bedrock_standard_endpoint(endpoint)
end

# ---------------------------------------------------------------------------
# Converse request mapping
# ---------------------------------------------------------------------------

function _bedrock_text_block(text::AbstractString)
    value = String(text)
    isempty(strip(value)) && return nothing
    return Dict{String,Any}("text" => value)
end

function _bedrock_cache_point(model::Model, opts::StreamOptions)
    retention = cache_mode(opts)
    retention == "none" && return nothing
    supports = _compat(model, "supportsCache", true)
    if supports === false || supports == false
        @debug "bedrock cache point omitted: model does not support prompt caching" _group=LOG_TAG model=model.id
        return nothing
    end
    point = Dict{String,Any}("type" => "default")
    retention == "long" && (point["ttl"] = "1h")
    return Dict{String,Any}("cachePoint" => point)
end

function _bedrock_user_content(message::UserMessage)
    blocks = Any[]
    if message.content isa AbstractString
        text = String(message.content)
        push!(blocks, Dict{String,Any}("text" => isempty(strip(text)) ? "<empty>" : text))
    else
        for content in message.content
            content isa TextContent || continue
            block = _bedrock_text_block(content.text)
            block === nothing || push!(blocks, block)
        end
        isempty(blocks) && push!(blocks, Dict{String,Any}("text" => "<empty>"))
    end
    return blocks
end

function _bedrock_assistant_content(message::AssistantMessage)
    blocks = Any[]
    for content in message.content
        if content isa TextContent
            block = _bedrock_text_block(content.text)
            block === nothing || push!(blocks, block)
        elseif content isa ThinkingContent
            content.redacted && continue
            reasoning = Dict{String,Any}("text" => content.thinking)
            content.thinking_signature === nothing ||
                (reasoning["signature"] = content.thinking_signature)
            push!(blocks, Dict{String,Any}("reasoningContent" =>
                Dict{String,Any}("reasoningText" => reasoning)))
        elseif content isa ToolCall
            push!(blocks, Dict{String,Any}("toolUse" => Dict{String,Any}(
                "toolUseId" => content.id,
                "name" => content.name,
                "input" => content.arguments)))
        end
    end
    return blocks
end

function _bedrock_tool_result_content(message::ToolResultMessage)
    blocks = Any[]
    for content in message.content
        content isa TextContent || continue
        block = _bedrock_text_block(content.text)
        block === nothing || push!(blocks, block)
    end
    isempty(blocks) && push!(blocks, Dict{String,Any}("text" => "<empty>"))
    return blocks
end

function _bedrock_messages(ctx::LLMContext, cache_point)
    messages = Any[]
    all_messages = ctx.messages
    i = 1
    while i <= length(all_messages)
        message = all_messages[i]
        if message isa UserMessage
            push!(messages, Dict{String,Any}("role" => "user",
                                             "content" => _bedrock_user_content(message)))
            i += 1
        elseif message isa AssistantMessage
            blocks = _bedrock_assistant_content(message)
            isempty(blocks) ||
                push!(messages, Dict{String,Any}("role" => "assistant", "content" => blocks))
            i += 1
        elseif message isa ToolResultMessage
            results = Any[]
            while i <= length(all_messages) && all_messages[i] isa ToolResultMessage
                result = all_messages[i]::ToolResultMessage
                push!(results, Dict{String,Any}("toolResult" => Dict{String,Any}(
                    "toolUseId" => result.tool_call_id,
                    "content" => _bedrock_tool_result_content(result),
                    "status" => result.is_error ? "error" : "success")))
                i += 1
            end
            push!(messages, Dict{String,Any}("role" => "user", "content" => results))
        else
            i += 1
        end
    end
    if cache_point !== nothing && !isempty(messages)
        last_message = messages[end]
        if last_message["role"] == "user"
            push!(last_message["content"], cache_point)
        end
    end
    return messages
end

function _bedrock_system(ctx::LLMContext, cache_point)
    parts = String[]
    for message in ctx.messages
        message isa SystemMessage || continue
        text = system_text(message)
        isempty(strip(text)) || push!(parts, text)
    end
    isempty(parts) && return nothing
    blocks = Any[Dict{String,Any}("text" => join(parts, "\n\n"))]
    cache_point === nothing || push!(blocks, cache_point)
    return blocks
end

function _bedrock_tool_choice(model::Model, opts::StreamOptions)
    value = get(model.compat, "toolChoice", nothing)
    value === nothing && (value = get(model.compat, "tool_choice", nothing))
    value === nothing && (value = get(opts.identity, "toolChoice", nothing))
    value === nothing && (value = get(opts.identity, "tool_choice", nothing))
    return value
end

function _bedrock_tool_choice_dict(choice)
    choice === nothing && return Dict{String,Any}("auto" => Dict{String,Any}())
    if choice isa Symbol || choice isa AbstractString
        value = lowercase(String(choice))
        value == "auto" && return Dict{String,Any}("auto" => Dict{String,Any}())
        (value == "any" || value == "required") &&
            return Dict{String,Any}("any" => Dict{String,Any}())
        return Dict{String,Any}("auto" => Dict{String,Any}())
    end
    if choice isa AbstractDict
        name = get(choice, "name", nothing)
        if name === nothing
            tool = get(choice, "tool", nothing)
            tool isa AbstractDict && (name = get(tool, "name", nothing))
        end
        name === nothing || return Dict{String,Any}("tool" => Dict{String,Any}("name" => String(name)))
    end
    return Dict{String,Any}("auto" => Dict{String,Any}())
end

function _bedrock_tool_config(model::Model, opts::StreamOptions, ctx::LLMContext, cache_point)
    tools = current_tools(ctx.messages)
    choice = _bedrock_tool_choice(model, opts)
    disable = choice isa Symbol || choice isa AbstractString ? lowercase(String(choice)) == "none" : false
    (isempty(tools) || disable) && return nothing
    specs = Any[]
    supports_strict = !has_exceeded_strict_tool_limits(opts.session_id)
    for tool in tools
        parameters, strict = strict_tool_parameters(tool, model; supports_default=supports_strict)
        spec = Dict{String,Any}(
            "name" => String(get(tool, "name", "")),
            "description" => String(get(tool, "description", "")),
            "inputSchema" => Dict{String,Any}("json" => parameters))
        strict === true && (spec["strict"] = true)
        push!(specs, Dict{String,Any}("toolSpec" => spec))
    end
    cache_point === nothing || push!(specs, cache_point)
    config = Dict{String,Any}("tools" => specs)
    config["toolChoice"] = _bedrock_tool_choice_dict(choice)
    return config
end

"""
    build_bedrock_body(model, ctx, opts) -> Dict{String,Any}

Map the transcript to a Bedrock Converse request: `messages`, `system`,
`inferenceConfig`, `toolConfig`, and cache points.
"""
function build_bedrock_body(model::Model, ctx::LLMContext, opts::StreamOptions)
    cache_point = _bedrock_cache_point(model, opts)
    body = Dict{String,Any}()
    body["messages"] = _bedrock_messages(ctx, cache_point)
    system = _bedrock_system(ctx, cache_point)
    system === nothing || (body["system"] = system)
    inference = Dict{String,Any}("maxTokens" => something(opts.max_tokens, model.max_tokens))
    opts.temperature === nothing || (inference["temperature"] = opts.temperature)
    body["inferenceConfig"] = inference
    tool_config = _bedrock_tool_config(model, opts, ctx, cache_point)
    tool_config === nothing || (body["toolConfig"] = tool_config)
    return body
end

# ---------------------------------------------------------------------------
# Stream event mapping
# ---------------------------------------------------------------------------

function _bedrock_stop_reason(reason::AbstractString)
    value = String(reason)
    value in ("end_turn", "stop_sequence") && return "stop"
    value in ("max_tokens", "model_context_window_exceeded") && return "length"
    value == "tool_use" && return "toolUse"
    return "error"
end

function _bedrock_usage!(usage::Usage, raw)
    raw isa AbstractDict || return usage
    usage.input = Int(get(raw, "inputTokens", usage.input))
    usage.output = Int(get(raw, "outputTokens", usage.output))
    usage.cache_read = Int(get(raw, "cacheReadInputTokens", usage.cache_read))
    usage.cache_write = Int(get(raw, "cacheWriteInputTokens", usage.cache_write))
    details = get(raw, "cacheDetails", nothing)
    if details isa AbstractVector
        total = 0
        for detail in details
            detail isa AbstractDict || continue
            get(detail, "ttl", nothing) == "1h" || continue
            total += Int(get(detail, "inputTokens", 0))
        end
        usage.cache_write_1h = total
    end
    usage.total_tokens = Int(get(raw, "totalTokens", usage.input + usage.output))
    return usage
end

function _bedrock_parse_arguments(text::AbstractString)
    value = strip(String(text))
    isempty(value) && return Dict{String,Any}(), nothing
    try
        parsed = json_parse(value)
        parsed isa AbstractDict ||
            return Dict{String,Any}(), "tool arguments are not a JSON object"
        return Dict{String,Any}(String(k) => plain(v) for (k, v) in parsed), nothing
    catch err
        return Dict{String,Any}(), "invalid tool arguments JSON: " * sprint(showerror, err)
    end
end

function _bedrock_text_delta!(s, partial, block_map, index, text, started)
    isempty(text) && return
    content_index = get(block_map, index, 0)
    if content_index == 0
        push!(partial.content, TextContent("", nothing))
        content_index = length(partial.content)
        block_map[index] = content_index
        push_event!(s, TextStartEvent(content_index, partial))
    end
    old = partial.content[content_index]::TextContent
    partial.content[content_index] = TextContent(old.text * text, old.text_signature)
    push_event!(s, TextDeltaEvent(content_index, text, partial))
    started[] = true
    return
end

function _bedrock_thinking_delta!(s, partial, block_map, index, reasoning, started)
    content_index = get(block_map, index, 0)
    if content_index == 0
        push!(partial.content, ThinkingContent("", nothing, false))
        content_index = length(partial.content)
        block_map[index] = content_index
        push_event!(s, ThinkingStartEvent(content_index, partial))
    end
    old = partial.content[content_index]::ThinkingContent
    text = get(reasoning, "text", nothing)
    signature = get(reasoning, "signature", nothing)
    redacted = get(reasoning, "redactedContent", nothing)
    thinking = old.thinking
    if text !== nothing && !isempty(String(text))
        thinking *= String(text)
        push_event!(s, ThinkingDeltaEvent(content_index, String(text), partial))
        started[] = true
    end
    if redacted !== nothing && !isempty(String(redacted))
        thinking = isempty(thinking) ? "[Reasoning redacted]" : thinking
        signature = String(redacted)
        push_event!(s, ThinkingDeltaEvent(content_index, "[Reasoning redacted]", partial))
        started[] = true
    end
    updated = ThinkingContent(thinking, signature === nothing ? old.thinking_signature : String(signature),
                              redacted !== nothing)
    partial.content[content_index] = updated
    return
end

function _bedrock_close_block!(s, partial, block_map, tool_buffers, index)
    content_index = get(block_map, index, 0)
    content_index == 0 && return
    block = partial.content[content_index]
    if block isa TextContent
        push_event!(s, TextEndEvent(content_index, block.text, partial))
    elseif block isa ThinkingContent
        push_event!(s, ThinkingEndEvent(content_index, block.thinking, partial))
    elseif block isa ToolCall
        text = haskey(tool_buffers, index) ? String(take!(tool_buffers[index])) : ""
        arguments, arguments_error = _bedrock_parse_arguments(text)
        call = ToolCall(block.id, block.name, arguments; arguments_error=arguments_error)
        partial.content[content_index] = call
        push_event!(s, ToolCallEndEvent(content_index, call, partial))
    end
    delete!(block_map, index)
    delete!(tool_buffers, index)
    return
end

function _consume_bedrock_stream(s, io, model, opts, partial, started)
    block_map = Dict{Int,Int}()
    tool_buffers = Dict{Int,IOBuffer}()
    stop_reason = "stop"
    while true
        is_aborted(opts.signal) && return "aborted"
        eof(io) && break
        headers, payload_text = try
            _read_bedrock_frame(io)
        catch err
            if err isa _BedrockFrameError
                partial.stop_reason = "error"
                partial.error_message = "Bedrock event stream frame validation failed: " * err.msg
                @error "bedrock event stream frame failed validation" _group=LOG_TAG model=model.id error=err.msg
                return "error"
            end
            rethrow()
        end
        message_type = String(get(headers, ":message-type", ""))
        exception_type = get(headers, ":exception-type", nothing)
        if message_type == "exception" || exception_type !== nothing
            name = exception_type === nothing ? "unknown" : String(exception_type)
            payload = try
                json_parse(payload_text)
            catch err
                nothing
            end
            message = payload isa AbstractDict ?
                      get(payload, "message", get(payload, "Message", nothing)) : nothing
            partial.stop_reason = "error"
            partial.error_message = message === nothing ?
                                    "Bedrock stream exception: " * name :
                                    "Bedrock " * name * ": " * String(message)
            return "error"
        end
        payload = try
            json_parse(payload_text)
        catch err
            partial.stop_reason = "error"
            partial.error_message = "Bedrock event stream payload was not valid JSON: " *
                                    sprint(showerror, err)
            @debug "bad bedrock event JSON" _group=LOG_TAG exception=(err, catch_backtrace())
            return "error"
        end
        payload isa AbstractDict || continue
        opts.on_provider_stream_event !== nothing &&
            try opts.on_provider_stream_event(payload, model) catch err
                @debug "provider stream observer failed" _group=LOG_TAG exception=(err, catch_backtrace())
            end
        kind, event = _bedrock_event_kind(headers, payload)
        if kind == "contentBlockDelta"
            index = Int(get(event, "contentBlockIndex", 0))
            delta = get(event, "delta", Dict{String,Any}())
            delta isa AbstractDict || continue
            if get(delta, "text", nothing) !== nothing
                _bedrock_text_delta!(s, partial, block_map, index,
                                     String(delta["text"]), started)
            elseif get(delta, "toolUse", nothing) isa AbstractDict &&
                   haskey(block_map, index)
                text = String(get(delta["toolUse"], "input", ""))
                if !isempty(text)
                    write(tool_buffers[index], text)
                    push_event!(s, ToolCallDeltaEvent(block_map[index], text, partial))
                    started[] = true
                end
            elseif get(delta, "reasoningContent", nothing) isa AbstractDict
                _bedrock_thinking_delta!(s, partial, block_map, index,
                                         delta["reasoningContent"], started)
            end
        elseif kind == "contentBlockStart"
            index = Int(get(event, "contentBlockIndex", 0))
            start = get(event, "start", Dict{String,Any}())
            tool_use = start isa AbstractDict ? get(start, "toolUse", nothing) : nothing
            if tool_use isa AbstractDict
                call = ToolCall(String(get(tool_use, "toolUseId", "")),
                                String(get(tool_use, "name", "")), Dict{String,Any}())
                push!(partial.content, call)
                content_index = length(partial.content)
                block_map[index] = content_index
                tool_buffers[index] = IOBuffer()
                push_event!(s, ToolCallStartEvent(content_index, partial))
                started[] = true
            end
        elseif kind == "contentBlockStop"
            _bedrock_close_block!(s, partial, block_map, tool_buffers,
                                  Int(get(event, "contentBlockIndex", 0)))
        elseif kind == "messageStop"
            raw = get(event, "stopReason", nothing)
            raw === nothing && continue
            stop_reason = _bedrock_stop_reason(String(raw))
            if stop_reason == "error"
                partial.stop_reason = "error"
                partial.error_message = "Provider stopped with: " * String(raw)
            end
        elseif kind == "metadata"
            _bedrock_usage!(partial.usage, get(event, "usage", nothing))
        end
    end
    for index in collect(keys(block_map))
        _bedrock_close_block!(s, partial, block_map, tool_buffers, index)
    end
    return stop_reason
end

# ---------------------------------------------------------------------------
# Provider entry point
# ---------------------------------------------------------------------------

function _bedrock_emit_error!(s, model::Model, partial::AssistantMessage, start_ns, message::String)
    partial.stop_reason = "error"
    partial.error_message = message
    partial.duration_ms = _duration_ms(start_ns)
    @error "bedrock request failed" _group=LOG_TAG model=model.id error=message
    push_event!(s, ErrorEvent("error", partial))
    return nothing
end

function _bedrock_emit_aborted!(s, partial::AssistantMessage, start_ns)
    partial.stop_reason = "aborted"
    partial.error_message = "Request aborted"
    partial.duration_ms = _duration_ms(start_ns)
    push_event!(s, ErrorEvent("aborted", partial))
    return nothing
end

function stream_bedrock(model::Model, ctx::LLMContext, opts::StreamOptions)
    return AssistantMessageEventStream() do s
        start_ns = time_ns()
        partial = empty_assistant(model)
        partial.thinking_level = opts.reasoning
        push_event!(s, StartEvent(partial))

        endpoint = bedrock_endpoint(model)
        if isempty(endpoint)
            return _bedrock_emit_error!(s, model, partial, start_ns,
                "Bedrock endpoint is not configured: set model.base_url or compat[\"bedrockEndpoint\"]")
        end
        region = bedrock_region(model, opts, endpoint)
        bearer = _bedrock_bearer_token(opts)
        skip_auth = bedrock_skip_auth(endpoint, opts)
        credentials = (skip_auth || bearer !== nothing) ? nothing : bedrock_credentials(opts)
        if !skip_auth && bearer === nothing && credentials === nothing
            return _bedrock_emit_error!(s, model, partial, start_ns,
                "Missing AWS credentials: set AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, " *
                "AWS_BEARER_TOKEN_BEDROCK, or configure ~/.aws/credentials")
        end

        url = _bedrock_converse_url(endpoint, model.id)
        body = build_bedrock_body(model, ctx, opts)
        if opts.on_payload !== nothing
            replaced = opts.on_payload(body, model)
            replaced !== nothing && (body = replaced)
        end
        payload = json_write(body)
        headers = Dict{String,String}("content-type" => "application/json",
                                      "accept" => "application/vnd.amazon.eventstream",
                                      "user-agent" => "pikit/0.1.0")
        if skip_auth
            @debug "bedrock auth skipped for custom endpoint" _group=LOG_TAG endpoint=endpoint
        elseif bearer !== nothing
            headers["authorization"] = "Bearer " * bearer
        else
            merge!(headers, _sigv4_authorization("POST", url, payload;
                access_key=credentials.access_key,
                secret_key=credentials.secret_key,
                session_token=credentials.session_token,
                region=region, service="bedrock"))
        end
        headers = merged_headers(headers, opts.headers)
        @debug "bedrock request" _group=LOG_TAG model=model.id region=region url=url

        max_retries = max(0, opts.max_retries)
        attempt = 0
        last_error = nothing
        while true
            attempt += 1
            started = Ref(false)
            outcome = try
                open_http_stream("POST", url, headers, payload; timeout_ms=opts.timeout_ms,
                                 signal=opts.signal) do io, status, resp_headers
                    opts.on_response !== nothing && opts.on_response(status, resp_headers, model)
                    request_id = get(resp_headers, "x-amzn-requestid", nothing)
                    request_id === nothing || (partial.response_id = String(request_id))
                    if status < 200 || status >= 300
                        return (:http_error, status, read_error_body(io), resp_headers)
                    end
                    return (:ok, _consume_bedrock_stream(s, io, model, opts, partial, started))
                end
            catch err
                is_aborted(opts.signal) && return (:aborted, err)
                return (:exception, err)
            end
            if outcome[1] === :ok
                stop = String(outcome[2])
                if stop == "aborted"
                    return _bedrock_emit_aborted!(s, partial, start_ns)
                end
                apply_cost!(partial.usage, model.cost)
                partial.duration_ms = _duration_ms(start_ns)
                if stop == "error"
                    partial.stop_reason = "error"
                    push_event!(s, ErrorEvent("error", partial))
                else
                    partial.stop_reason = stop
                    push_event!(s, DoneEvent(stop, partial))
                end
                return
            elseif outcome[1] === :aborted
                return _bedrock_emit_aborted!(s, partial, start_ns)
            elseif outcome[1] === :http_error
                status, body_text, resp_headers = outcome[2], outcome[3], outcome[4]
                last_error = "HTTP $(status): $(body_text)"
                if status == 400 && is_strict_tool_limit_error(body_text)
                    mark_strict_tool_limits_exceeded(opts.session_id)
                end
                if should_provider_retry(status) && attempt <= max_retries && !started[]
                    wait_ms = something(retry_after_ms(resp_headers; cap_ms=opts.max_retry_delay_ms),
                                        backoff_ms(attempt; cap_ms=opts.max_retry_delay_ms))
                    @warn "provider HTTP retry" _group=LOG_TAG status=status attempt=attempt
                    sleep_abortable(wait_ms / 1000, opts.signal) &&
                        return _bedrock_emit_aborted!(s, partial, start_ns)
                    continue
                end
            else
                last_error = sprint(showerror, outcome[2])
                if attempt <= max_retries && !started[]
                    wait_ms = backoff_ms(attempt; cap_ms=opts.max_retry_delay_ms)
                    @warn "provider connection retry" _group=LOG_TAG attempt=attempt
                    sleep_abortable(wait_ms / 1000, opts.signal) &&
                        return _bedrock_emit_aborted!(s, partial, start_ns)
                    continue
                end
            end
            partial.stop_reason = "error"
            partial.error_message = something(last_error, "Bedrock request failed")
            partial.duration_ms = _duration_ms(start_ns)
            @error "bedrock request failed" _group=LOG_TAG model=model.id error=partial.error_message
            push_event!(s, ErrorEvent("error", partial))
            return
        end
    end
end
