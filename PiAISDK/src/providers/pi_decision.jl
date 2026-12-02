const LOG_TAG = "ai_provider_pi_decision"

function _pi_decision_context(ctx::ClassifierContext)
    context = Dict{String,Any}("state" => ctx.state)
    if !isempty(ctx.images)
        context["images"] = Any[Dict{String,Any}(
            "data" => img.data, "mimeType" => img.mime_type) for img in ctx.images]
    end
    !isempty(ctx.questions) &&
        (context["questions"] = Dict{String,Any}(name => _classifier_question_json(q)
                                                   for (name, q) in ctx.questions))
    return context
end

function _classifier_question_json(q::ClassifierQuestion)
    return Dict{String,Any}(
        "type" => q.type,
        "instructions" => q.instructions,
        "criteria" => q.criteria,
        "levels" => q.levels,
        "trueMeaning" => q.true_meaning,
        "falseMeaning" => q.false_meaning,
    )
end

function _pi_decision_usage(model::Model, raw)
    usage = Usage()
    raw isa AbstractDict || return usage
    usage.input = Int(get(raw, "input", get(raw, "inputTokens", 0)))
    usage.output = Int(get(raw, "output", get(raw, "outputTokens", 0)))
    usage.cache_read = Int(get(raw, "cacheRead", 0))
    usage.cache_write = Int(get(raw, "cacheWrite", 0))
    usage.total_tokens = Int(get(raw, "totalTokens", usage.input + usage.output +
                                                        usage.cache_read + usage.cache_write))
    cost = get(raw, "cost", nothing)
    if cost isa AbstractDict
        usage.cost = Cost(
            input = Float64(get(cost, "input", 0.0)),
            output = Float64(get(cost, "output", 0.0)),
            cache_read = Float64(get(cost, "cacheRead", 0.0)),
            cache_write = Float64(get(cost, "cacheWrite", 0.0)),
            total = Float64(get(cost, "total", 0.0)),
            total_from_provider = get(cost, "totalFromProvider", nothing) === true ? true : nothing,
        )
    else
        apply_cost!(usage, model.cost)
    end
    return usage
end

function _classify_pi_decision(model::Model, ctx::ClassifierContext, opts::StreamOptions)
    body = Dict{String,Any}(
        "model" => model.id,
        "context" => _pi_decision_context(ctx),
        "options" => Dict{String,Any}(),
    )
    opts.session_id === nothing || (body["options"]["sessionId"] = opts.session_id)
    if opts.on_payload !== nothing
        replaced = opts.on_payload(body, model)
        replaced !== nothing && (body = replaced)
    end
    url = rstrip(model.base_url, '/') * "/decision"
    headers = merged_headers(Dict{String,String}(
        "content-type" => "application/json",
        "authorization" => "Bearer $(something(opts.api_key, ""))",
        "user-agent" => "pikit/0.3.0",
    ), opts.headers)
    response = try
        HTTP.request("POST", url; headers=headers, body=json_write(body), retry=false,
                     status_exception=false,
                     readtimeout=opts.timeout_ms === nothing ? 600_000 : opts.timeout_ms,
                     connect_timeout=30_000)
    catch err
        return _classifier_error(model, "Pi Decision request failed: $(sprint(showerror, err))")
    end
    if response.status < 200 || response.status >= 300
        return _classifier_error(model,
            "HTTP $(response.status): $(first(String(copy(response.body)), 4000))")
    end
    parsed = try
        json_parse(String(copy(response.body)))
    catch err
        return _classifier_error(model, "Invalid Pi Decision response JSON: $(sprint(showerror, err))")
    end
    raw_answers = get(parsed, "answers", nothing)
    raw_answers isa AbstractDict ||
        return _classifier_error(model, "Provider returned no answers")
    answers = Dict{String,ClassifierAnswer}()
    try
        for (name, q) in ctx.questions
            haskey(raw_answers, name) || error("Provider did not return an answer for $name")
            answers[name] = _decision_answer(name, q, raw_answers[name])
        end
    catch err
        return _classifier_error(model, sprint(showerror, err))
    end
    response_id = get(parsed, "responseId", nothing)
    return ClassifierResult(answers, _pi_decision_usage(model, get(parsed, "usage", nothing)),
                            "stop", nothing,
                            response_id isa AbstractString ? String(response_id) : nothing)
end
