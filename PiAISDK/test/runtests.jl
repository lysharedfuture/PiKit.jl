using Test
using Logging

const TEST_AGENT_DIR = mktempdir()
ENV["PIKIT_AGENT_DIR"] = TEST_AGENT_DIR
ENV["PIKIT_OFFLINE"] = "1"

using PiAISDK

const AI = PiAISDK

include("mock/server.jl")
include("ai/json_codec.jl")
include("ai/sse.jl")
include("ai/schema.jl")
include("ai/constrained_sampling.jl")
include("ai/telemetry_integration.jl")
include("ai/retry.jl")
include("ai/overflow.jl")
include("ai/models.jl")
include("ai/credentials.jl")
include("ai/event_stream.jl")
include("ai/faux.jl")
include("ai/options.jl")
include("ai/model_types.jl")
include("ai/registry.jl")
include("ai/openai.jl")
include("ai/openai_responses.jl")
include("ai/azure_responses.jl")
include("ai/anthropic.jl")
include("ai/google_generative.jl")
include("ai/google_vertex.jl")
include("ai/mistral.jl")
include("ai/bedrock_sigv4.jl")
include("ai/bedrock_stream.jl")
include("ai/bedrock_request.jl")
include("ai/images.jl")
include("ai/classifiers.jl")
include("ai/credentials_store.jl")
include("ai/oauth.jl")
include("logging_boundary.jl")
