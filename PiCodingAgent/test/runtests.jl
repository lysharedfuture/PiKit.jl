using Test
using Logging

const TEST_AGENT_DIR = mktempdir()
ENV["PIKIT_AGENT_DIR"] = TEST_AGENT_DIR

using PiAISDK
import fd_jll
import ripgrep_jll
using PiAgentCore
using PiCodingAgent

const AI = PiAISDK
const AC = PiAgentCore
const CA = PiCodingAgent

include("coding/truncate.jl")
include("coding/path_utils.jl")
include("coding/read.jl")
include("coding/edit.jl")
include("coding/write.jl")
include("coding/bash.jl")
include("coding/shell_env.jl")
include("coding/search.jl")
include("coding/operations.jl")
include("coding/tool_details.jl")
include("coding/registry.jl")
include("coding/system_prompt.jl")
include("coding/skills.jl")
include("coding/session.jl")
include("coding/custom_message.jl")
include("coding/compaction.jl")
include("coding/config.jl")
include("coding/runtime.jl")
include("coding/mcp_integration.jl")
