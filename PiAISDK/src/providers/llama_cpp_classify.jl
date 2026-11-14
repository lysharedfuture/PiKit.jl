const LOG_TAG = "ai_provider_llama_cpp_classify"

function _llama_post(model::Model, path::String, body::Dict{String,Any}, opts::StreamOptions)
    url = rstrip(model.base_url, '/') * path
    headers = merged_headers(Dict{String,String}("content-type" => "application/json",
                                                 "user-agent" => "pikit/0.1.0"), opts.headers)
    response = HTTP.request("POST", url; headers=headers, body=json_write(body), retry=false,
                            status_exception=false,
                            readtimeout=opts.timeout_ms === nothing ? 600_000 : opts.timeout_ms,
                            connect_timeout=30_000)
    (response.status < 200 || response.status >= 300) &&
        error("HTTP $(response.status): $(first(String(copy(response.body)), 4000))")
    return json_parse(String(copy(response.body)))
end

function _llama_labels(q::ClassifierQuestion)
    q.type == "choice" && return collect(keys(q.criteria))
    q.type == "score" && return copy(q.levels)
    return ["Yes", "No"]
end

function _classifier_prompt(ctx::ClassifierContext)
    lines = String["Task: answer each of the following questions about the state."]
    for (name, q) in sort(collect(ctx.questions); by=first)
        labels = _llama_labels(q)
        push!(lines, "Question $(name): $(q.instructions)")
        if q.type == "choice"
            for (v, desc) in sort(collect(q.criteria); by=first)
                push!(lines, isempty(desc) ? "  - $v" : "  - $v: $desc")
            end
        elseif q.type == "score"
            push!(lines, "  Score from: $(join(labels, ", "))")
        else
            q.true_meaning === nothing || push!(lines, "  Yes means: $(q.true_meaning)")
            q.false_meaning === nothing || push!(lines, "  No means: $(q.false_meaning)")
        end
    end
    push!(lines, "State:")
    push!(lines, json_write(ctx.state))
    return join(lines, "\n")
end

function _llama_token_probs(model::Model, prompt::String, depth::Int, opts::StreamOptions)
    body = Dict{String,Any}("prompt" => prompt, "n_predict" => 1, "n_probs" => depth,
                            "temperature" => 0.0, "samplers" => String[])
    parsed = _llama_post(model, "/completion", body, opts)
    cps = get(parsed, "completion_probabilities", Any[])
    isempty(cps) && return Dict{String,Float64}(), parsed
    probs = get(cps[1], "probs", Any[])
    out = Dict{String,Float64}()
    for entry in probs
        entry isa AbstractDict || continue
        tok = get(entry, "tok_str", nothing)
        p = get(entry, "prob", nothing)
        tok === nothing && continue
        out[String(tok)] = Float64(p === nothing ? 0.0 : p)
    end
    return out, parsed
end

function _llama_label_prob(probs::Dict{String,Float64}, label::String)
    for candidate in (label, " $(label)", lowercase(label), " $(lowercase(label))")
        haskey(probs, candidate) && return probs[candidate]
    end
    return nothing
end

function _llama_validate_labels(model::Model, labels::Vector{String}, opts::StreamOptions)
    for label in unique(labels)
        parsed = _llama_post(model, "/tokenize", Dict{String,Any}("content" => label), opts)
        tokens = get(parsed, "tokens", Any[])
        length(tokens) == 1 ||
            error("label \"$label\" is not a single token (got $(length(tokens)))")
    end
    return nothing
end

function _llama_readout(model::Model, ctx::ClassifierContext, opts::StreamOptions)
    all_labels = [l for q in values(ctx.questions) for l in _llama_labels(q)]
    _llama_validate_labels(model, all_labels, opts)
    rendered = _llama_post(model, "/apply-template", Dict{String,Any}(
        "messages" => [Dict{String,Any}("role" => "user", "content" => _classifier_prompt(ctx))],
        "chat_template_kwargs" => Dict{String,Any}("enable_thinking" => false),
    ), opts)
    prompt = String(get(rendered, "prompt", ""))
    isempty(prompt) && error("llama.cpp apply-template returned an empty prompt")
    label_count = sum(q -> length(_llama_labels(q)), values(ctx.questions); init=0)
    depth = max(64, 20 * max(label_count, 1))
    probs, parsed = _llama_token_probs(model, prompt, depth, opts)
    labels = Dict{String,Vector{String}}(name => _llama_labels(q) for (name, q) in ctx.questions)
    missing = [l for ls in values(labels) for l in ls if _llama_label_prob(probs, l) === nothing]
    if !isempty(missing)
        probs, parsed = _llama_token_probs(model, prompt, depth * 4, opts)
        missing = [l for ls in values(labels) for l in ls if _llama_label_prob(probs, l) === nothing]
        isempty(missing) || error("llama.cpp did not report probabilities for label(s): $(join(missing, ", "))")
    end
    answers = Dict{String,ClassifierAnswer}()
    for (name, q) in ctx.questions
        ls = labels[name]
        values_ = [(_llama_label_prob(probs, l), l) for l in ls]
        any(v -> v[1] === nothing, values_) && error("missing label probability for $name")
        exps = exp.(Float64[v[1] for v in values_])
        total = sum(exps)
        probabilities = Dict{String,Float64}(l => e / total for (e, (_, l)) in zip(exps, values_))
        best = argmax(probabilities)
        if q.type == "score"
            score = tryparse(Float64, best)
            answers[name] = ClassifierAnswer(name, "score", best; score=score,
                confidence=probabilities[best], probabilities=probabilities)
        elseif q.type == "bool"
            answers[name] = ClassifierAnswer(name, "bool", best == "Yes" ? "true" : "false",
                confidence=probabilities[best], probabilities=probabilities)
        else
            answers[name] = ClassifierAnswer(name, "choice", best,
                confidence=probabilities[best], probabilities=probabilities)
        end
    end
    usage = Usage()
    usage.input = Int(get(parsed, "tokens_evaluated", 0))
    usage.output = Int(get(parsed, "tokens_predicted", 0))
    usage.total_tokens = usage.input + usage.output
    return ClassifierResult(answers, usage, "stop", nothing)
end

function _classify_llama(model::Model, ctx::ClassifierContext, opts::StreamOptions)
    try
        return _llama_readout(model, ctx, opts)
    catch err
        return _classifier_error(model, "llama.cpp classification failed: $(sprint(showerror, err))")
    end
end
