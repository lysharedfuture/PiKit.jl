module PiAISDK

using Logging
using Dates
using Random
using JSON
using HTTP
using PiSchema: PiSchema
using PiTelemetry: PiTelemetry

include("types.jl")
include("json.jl")
include("abort.jl")
include("event_stream.jl")
include("sse.jl")
include("schema.jl")
include("telemetry.jl")
include("models.jl")
include("credentials.jl")
include("auth/store.jl")
include("auth/oauth.jl")
include("retry.jl")
include("cache_warming.jl")
include("overflow.jl")
include("providers/common.jl")
include("providers/http_utils.jl")
include("providers/openai_completions.jl")
include("providers/openai_responses.jl")
include("providers/azure_responses.jl")
include("providers/anthropic_messages.jl")
include("providers/google.jl")
include("providers/mistral.jl")
include("providers/bedrock.jl")
include("providers/openrouter_images.jl")
include("providers/openai_decisions.jl")
include("providers/pi_decision.jl")
include("providers/llama_cpp_classify.jl")
include("providers/classify.jl")
include("providers/faux.jl")
include("providers/registry.jl")

export AbstractContent, TextContent, ImageContent, ThinkingContent, ToolCall,
       Cost, Usage, empty_usage, token_total, copy_usage, apply_cost!,
       AbstractMessage, AbstractAgentMessage, SystemMessage, UserMessage,
       AssistantMessage, ToolResultMessage, DeferredHandle, as_content,
       Model, ModelCost, ToolDeclaration, ConstrainedSampling, json_schema_sampling,
       grammar_sampling, AbortToken, abort!, on_abort, is_aborted,
       StreamOptions, LLMContext, normalize_context, empty_assistant,
       AbstractAssistantMessageEvent, StartEvent, TextStartEvent, TextDeltaEvent,
       TextEndEvent, ThinkingStartEvent, ThinkingDeltaEvent, ThinkingEndEvent,
       ToolCallStartEvent, ToolCallDeltaEvent, ToolCallEndEvent, DoneEvent, ErrorEvent,
       AssistantMessageEventStream, push_event!, result, finish!,
       foreach_sse, SSEEvent, json_parse, json_write, to_json, message_to_json,
       message_from_json, content_from_json, usage_to_json, usage_from_json,
       validate_arguments, load_models, load_user_models, all_models, find_model,
       resolve_api_key, is_retryable_assistant_error, is_retryable_error_text,
       is_non_retryable_error, retry_delay_ms, is_context_overflow,
       PROVIDERS, register_provider!, provider_registered, provider_spec,
       provider_fetch_deferred, provider_cancel_deferred, stream, fetch_deferred,
       AI_TELEMETRY_SCHEMA,
       faux_text, faux_thinking, faux_tool_call, faux_assistant_message,
       set_responses!, append_responses!, reset_faux!, faux_call_count,
       faux_last_context, faux_last_model, load_faux_responses,
       register_faux_provider!, EMPTY_USAGE, THINKING_LEVELS, STOP_REASONS, time_millis,
       plain, sleep_abortable, ClassifierQuestion, ClassifierContext, ClassifierAnswer,
       ClassifierResult, generate_image, classify,
       CACHE_WARMING_MAX_AGE_MS, CACHE_WARMING_MAX_IDLE_AGE_MS,
       CACHE_WARMING_MINIMUM_EXPECTED_SAVINGS, CACHE_WARMING_IDLE_CONTINUATION_PROBABILITY,
       get_cache_warming_delay_ms, get_prompt_cache_ttl_ms, is_cache_warming_replayable,
       get_cache_warming_request_options, evaluate_cache_warming

function __init__()
    register_provider!("openai-completions", stream_openai)
    register_provider!("anthropic-messages", stream_anthropic)
    register_provider!("faux", stream_faux; model=Model("faux-1", "Faux Model", "faux", "faux",
                                                        "http://faux.invalid"; reasoning=true))
    register_provider!("openai-responses", stream_openai_responses;
        id="openai-responses", base_url="https://api.openai.com/v1",
        env=Dict{String,Vector{String}}("api_key" => ["OPENAI_API_KEY"]), auth=:api_key)
    register_provider!("google-generative-ai", stream_google_generative;
        id="google-generative-ai", base_url="https://generativelanguage.googleapis.com/v1beta",
        env=Dict{String,Vector{String}}("api_key" => ["GEMINI_API_KEY", "GOOGLE_API_KEY"]), auth=:api_key)
    register_provider!("google-vertex", stream_google_vertex;
        id="google-vertex", base_url="https://us-central1-aiplatform.googleapis.com/v1",
        env=Dict{String,Vector{String}}("api_key" => ["GOOGLE_VERTEX_ACCESS_TOKEN"]), auth=:api_key)
    register_provider!("bedrock-converse-stream", stream_bedrock;
        id="bedrock-converse-stream",
        base_url="https://bedrock-runtime.us-east-1.amazonaws.com",
        env=Dict{String,Vector{String}}("api_key" => ["AWS_BEARER_TOKEN_BEDROCK"]), auth=:api_key)
    register_provider!("mistral-conversations", stream_mistral;
        id="mistral-conversations", base_url="https://api.mistral.ai",
        env=Dict{String,Vector{String}}("api_key" => ["MISTRAL_API_KEY"]), auth=:api_key)
    register_provider!("azure-openai-responses", stream_azure_responses;
        id="azure-openai-responses",
        env=Dict{String,Vector{String}}("api_key" => ["AZURE_OPENAI_API_KEY"],
                                        "endpoint" => ["AZURE_OPENAI_ENDPOINT"]), auth=:api_key)
    return nothing
end

end # module PiAISDK
