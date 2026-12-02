const LOG_TAG = "ai_provider_openai_decisions"

const MAX_DECISION_IMAGES = 128

function _classifier_error(model::Model, message::String)
    return ClassifierResult(Dict{String,ClassifierAnswer}(), Usage(), "error", message)
end

function _decision_auth_rejected(model::Model, opts::StreamOptions)
    kind = lowercase(String(get(model.compat, "authType",
        get(opts.env, "PIKIT_AUTH_TYPE", get(opts.env, "authType", "")))))
    return kind == "oauth" || credential_type(model.provider) == "oauth"
end

function _decision_question(name::String, q::ClassifierQuestion)
    if q.type == "choice"
        choices = [isempty(desc) ? Dict{String,Any}("value" => v) :
                   Dict{String,Any}("value" => v, "description" => desc)
                   for (v, desc) in sort(collect(q.criteria); by=first)]
        return Dict{String,Any}("type" => "choice", "name" => name,
                                "instructions" => q.instructions, "choices" => choices)
    elseif q.type == "score"
        return Dict{String,Any}("type" => "score", "name" => name,
                                "instructions" => q.instructions,
                                "levels" => [Dict{String,Any}("label" => l) for l in q.levels])
    else
        meanings = String[]
        q.true_meaning === nothing || push!(meanings, "True means: $(q.true_meaning)")
        q.false_meaning === nothing || push!(meanings, "False means: $(q.false_meaning)")
        instructions = isempty(meanings) ? q.instructions :
                       string(q.instructions, "\n\n", join(meanings, "\n"))
        return Dict{String,Any}("type" => "predicate", "name" => name,
                                "instructions" => instructions)
    end
end

function _decision_input(ctx::ClassifierContext)
    state = json_write(ctx.state)
    isempty(ctx.images) && return state
    parts = Any[Dict{String,Any}("type" => "input_text", "text" => state)]
    for img in ctx.images
        push!(parts, Dict{String,Any}("type" => "input_image",
            "image_url" => "data:$(img.mime_type);base64,$(img.data)"))
    end
    return [Dict{String,Any}("role" => "user", "content" => parts)]
end

function _decision_probabilities(value)
    probs = Dict{String,Float64}()
    if value isa AbstractVector
        for entry in value
            entry isa AbstractDict || continue
            v = get(entry, "value", nothing)
            p = get(entry, "probability", get(entry, "prob", nothing))
            v === nothing && continue
            probs[String(v)] = Float64(p === nothing ? 0.0 : p)
        end
    elseif value isa AbstractDict
        for (k, p) in value
            probs[String(k)] = Float64(p)
        end
    end
    return probs
end

function _decision_answer(name::String, q::ClassifierQuestion, raw)
    raw isa AbstractDict || error("missing answer for $name")
    typ = String(get(raw, "type", q.type == "bool" ? "predicate" : q.type))
    if typ == "choice"
        label = String(get(raw, "choice", ""))
        isempty(label) && error("missing choice for $name")
        probs = _decision_probabilities(get(raw, "probabilities", nothing))
        total = sum(values(probs); init=0.0)
        total > 0 && (probs = Dict{String,Float64}(k => v / total for (k, v) in probs))
        conf = isempty(probs) ? 0.0 : maximum(values(probs))
        return ClassifierAnswer(name, "choice", label; confidence=conf, probabilities=probs)
    elseif typ == "score"
        score = Float64(get(raw, "score", 0.0))
        conf = Float64(get(raw, "confidence", 0.0))
        return ClassifierAnswer(name, "score", string(score); score=score, confidence=conf)
    else
        prob = Float64(get(raw, "probability", 0.0))
        label = prob >= 0.5 ? "true" : "false"
        return ClassifierAnswer(name, "bool", label; confidence=prob,
                                probabilities=Dict("true" => prob, "false" => 1.0 - prob))
    end
end

function _classify_decisions(model::Model, ctx::ClassifierContext, opts::StreamOptions)
    _decision_auth_rejected(model, opts) &&
        return _classifier_error(model, "authType=oauth is not supported by openai-decisions")
    length(ctx.images) > MAX_DECISION_IMAGES &&
        return _classifier_error(model, "openai-decisions accepts at most $MAX_DECISION_IMAGES images, got $(length(ctx.images))")
    body = Dict{String,Any}(
        "model" => model.id,
        "input" => _decision_input(ctx),
        "questions" => [_decision_question(name, q) for (name, q) in sort(collect(ctx.questions); by=first)],
    )
    if opts.on_payload !== nothing
        replaced = opts.on_payload(body, model)
        replaced !== nothing && (body = replaced)
    end
    url = rstrip(model.base_url, '/') * "/decisions"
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
        return _classifier_error(model, "Classification request failed: $(sprint(showerror, err))")
    end
    if response.status < 200 || response.status >= 300
        hint = response.status == 504 ?
            " (504: request timed out at the gateway; very large inputs exceed the limit)" : ""
        return _classifier_error(model,
            "HTTP $(response.status)$(hint): $(first(String(copy(response.body)), 4000))")
    end
    parsed = try
        json_parse(String(copy(response.body)))
    catch err
        return _classifier_error(model, "Invalid classification response JSON: $(sprint(showerror, err))")
    end
    raw_answers = get(parsed, "answers", nothing)
    raw_answers isa AbstractVector ||
        return _classifier_error(model, "Provider returned no answers")
    by_name = Dict{String,Any}()
    for a in raw_answers
        a isa AbstractDict && haskey(a, "name") && (by_name[String(a["name"])] = a)
    end
    answers = Dict{String,ClassifierAnswer}()
    try
        for (name, q) in ctx.questions
            haskey(by_name, name) || error("Provider did not return an answer for $name")
            answers[name] = _decision_answer(name, q, by_name[name])
        end
    catch err
        return _classifier_error(model, sprint(showerror, err))
    end
    usage = Usage()
    u = get(parsed, "usage", nothing)
    if u isa AbstractDict
        usage.input = Int(get(u, "input_tokens", get(u, "prompt_tokens", 0)))
        usage.output = Int(get(u, "output_tokens", get(u, "completion_tokens", 0)))
        usage.total_tokens = Int(get(u, "total_tokens", usage.input + usage.output))
        apply_cost!(usage, model.cost)
    end
    response_id = get(parsed, "responseId", nothing)
    return ClassifierResult(answers, usage, "stop", nothing,
                            response_id isa AbstractString ? String(response_id) : nothing)
end
