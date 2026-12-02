const LOG_TAG = "ai_provider_classify"

"""
    classify(model, ctx, opts=StreamOptions()) -> ClassifierResult

Classify a [`ClassifierContext`](@ref) with a classifier model. Supported APIs
are `openai-decisions`, `pi-decision`, and `llama-cpp-classify`; any other model type or API
returns a result with `stop_reason="error"`.
"""
function classify(model::Model, ctx::ClassifierContext, opts::StreamOptions=StreamOptions())
    model.type == "classifier" ||
        return _classifier_error(model, "classify requires a model with type=\"classifier\"")
    model.api == "openai-decisions" && return _classify_decisions(model, ctx, opts)
    model.api == "pi-decision" && return _classify_pi_decision(model, ctx, opts)
    model.api == "llama-cpp-classify" && return _classify_llama(model, ctx, opts)
    return _classifier_error(model, "Unsupported classifier API: $(model.api)")
end
