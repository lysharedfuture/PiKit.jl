const LOG_TAG = "ai_provider_openrouter_images"

function _image_error(model::Model, message::String)
    return empty_assistant(model; stop_reason="error", error_message=message)
end

function _image_messages(ctx::LLMContext)
    out = Any[]
    for m in ctx.messages
        if m isa SystemMessage
            text = system_text(m)
            isempty(text) || push!(out, Dict{String,Any}("role" => "system", "content" => text))
        elseif m isa UserMessage
            parts = Any[]
            if m.content isa AbstractString
                push!(parts, Dict{String,Any}("type" => "text", "text" => String(m.content)))
            else
                for c in m.content
                    c isa TextContent && push!(parts, Dict{String,Any}("type" => "text", "text" => c.text))
                    c isa ImageContent && push!(parts, Dict{String,Any}("type" => "image_url",
                        "image_url" => Dict{String,Any}("url" => "data:$(c.mime_type);base64,$(c.data)")))
                end
            end
            isempty(parts) || push!(out, Dict{String,Any}("role" => "user", "content" => parts))
        elseif m isa AssistantMessage
            text = content_text(m.content)
            isempty(text) || push!(out, Dict{String,Any}("role" => "assistant", "content" => text))
        end
    end
    return out
end

function _data_url_image(url)
    m = match(r"^data:([^;]+);base64,(.+)$"s, String(url))
    m === nothing && return nothing
    return ImageContent(m.captures[2], m.captures[1])
end

function _image_usage!(usage::Usage, body)
    u = get(body, "usage", nothing)
    u isa AbstractDict || return
    usage.input = Int(get(u, "prompt_tokens", get(u, "input_tokens", 0)))
    usage.output = Int(get(u, "completion_tokens", get(u, "output_tokens", 0)))
    usage.total_tokens = Int(get(u, "total_tokens", usage.input + usage.output))
    return nothing
end

"""
    generate_image(model, ctx, opts=StreamOptions()) -> AssistantMessage

Generate images with an `openrouter-images` model. The request is non-streaming;
`ctx` supplies the prompt text and optional input images. The returned message
contains [`ImageContent`](@ref) blocks parsed from the response data URLs, and
`stop_reason="error"` when the provider returned no image.
"""
function generate_image(model::Model, ctx::LLMContext, opts::StreamOptions=StreamOptions())
    model.type == "image" ||
        return _image_error(model, "generate_image requires a model with type=\"image\"")
    url = rstrip(model.base_url, '/') * "/chat/completions"
    body = Dict{String,Any}(
        "model" => model.id,
        "messages" => _image_messages(ctx),
        "modalities" => "text" in model.output ? ["image", "text"] : ["image"],
    )
    if opts.on_payload !== nothing
        replaced = opts.on_payload(body, model)
        replaced !== nothing && (body = replaced)
    end
    headers = merged_headers(Dict{String,String}(
        "content-type" => "application/json",
        "authorization" => "Bearer $(something(opts.api_key, ""))",
        "user-agent" => "pikit/0.1.0",
    ), opts.headers)
    response = try
        HTTP.request("POST", url; headers=headers, body=json_write(body), retry=false,
                     status_exception=false, readtimeout=opts.timeout_ms === nothing ? 600_000 : opts.timeout_ms,
                     connect_timeout=30_000)
    catch err
        return _image_error(model, "Image request failed: $(sprint(showerror, err))")
    end
    if response.status < 200 || response.status >= 300
        return _image_error(model,
            "HTTP $(response.status): $(first(String(copy(response.body)), 4000))")
    end
    parsed = try
        json_parse(String(copy(response.body)))
    catch err
        return _image_error(model, "Invalid image response JSON: $(sprint(showerror, err))")
    end
    choices = get(parsed, "choices", Any[])
    if isempty(choices)
        return _image_error(model, "Provider returned no choices")
    end
    message = get(choices[1], "message", Dict{String,Any}())
    content = AbstractContent[]
    text = get(message, "content", nothing)
    if text isa AbstractString && !isempty(text)
        push!(content, TextContent(text))
    elseif text isa AbstractVector
        for part in text
            part isa AbstractDict && get(part, "type", "") == "text" &&
                push!(content, TextContent(String(get(part, "text", ""))))
        end
    end
    found = 0
    for img in get(message, "images", Any[])
        img isa AbstractDict || continue
        raw = get(img, "image_url", nothing)
        raw isa AbstractDict && (raw = get(raw, "url", nothing))
        raw isa AbstractString || continue
        image = _data_url_image(raw)
        image === nothing && continue
        push!(content, image)
        found += 1
    end
    if found == 0
        return _image_error(model, "Provider returned no images")
    end
    msg = empty_assistant(model)
    msg.content = content
    msg.stop_reason = "stop"
    _image_usage!(msg.usage, parsed)
    apply_cost!(msg.usage, model.cost)
    return msg
end
