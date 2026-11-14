const LOG_TAG = "ai_provider_azure_responses"

function _azure_env(opts::StreamOptions, key::String)
    v = get(opts.env, key, nothing)
    v !== nothing && return String(v)
    return get(ENV, key, nothing)
end

function _azure_deployment(model::Model, opts::StreamOptions)
    mapped = get(model.compat, "azureDeployment", nothing)
    mapped !== nothing && return String(mapped)
    direct = _azure_env(opts, "AZURE_OPENAI_DEPLOYMENT")
    direct !== nothing && return direct
    map = _azure_env(opts, "AZURE_OPENAI_DEPLOYMENT_NAME_MAP")
    if map !== nothing
        for entry in split(map, ',')
            parts = split(entry, '='; limit=2)
            length(parts) == 2 && strip(parts[1]) == model.id && return String(strip(parts[2]))
        end
    end
    return model.id
end

function azure_responses_url(model::Model, opts::StreamOptions)
    endpoint = get(model.compat, "azureEndpoint", nothing)
    endpoint === nothing && (endpoint = _azure_env(opts, "AZURE_OPENAI_ENDPOINT"))
    if endpoint === nothing && !isempty(model.base_url)
        endpoint = model.base_url
    end
    endpoint === nothing && return nothing, "Azure OpenAI endpoint is not configured (AZURE_OPENAI_ENDPOINT or model.base_url)"
    api_version = get(model.compat, "azureApiVersion", nothing)
    api_version === nothing && (api_version = _azure_env(opts, "AZURE_OPENAI_API_VERSION"))
    api_version === nothing && return nothing, "Azure OpenAI api-version is not configured (AZURE_OPENAI_API_VERSION)"
    deployment = _azure_deployment(model, opts)
    url = string(rstrip(String(endpoint), '/'), "/openai/deployments/", deployment,
                 "/responses?api-version=", String(api_version))
    return url, nothing
end

"""
    stream_azure_responses(model, ctx, opts)

Azure OpenAI Responses adapter. Resolves the resource endpoint, deployment and
api-version from `model.compat`, the model id or `AZURE_OPENAI_*` environment
variables, uses the `api-key` header, and reuses the OpenAI Responses request
and event mapping.
"""
function stream_azure_responses(model::Model, ctx::LLMContext, opts::StreamOptions)
    url, err = azure_responses_url(model, opts)
    headers = Dict{String,String}("api-key" => something(opts.api_key, ""))
    return stream_responses(model, ctx, opts; url=something(url, ""),
        extra_headers=headers, bearer=false, error_before_request=err)
end
