"""
PiMCP
Independent MCP client: JSON-RPC 2.0, stdio/Pipe/Streamable HTTP transports,
tools/resources/prompts, content conversion, output limits, naming/config
helpers, and client OAuth. Does not depend on `PiAISDK`.
"""
module PiMCP

using Base64
using Dates
using HTTP
using JSON
using Logging
using Random
using SHA
using Sockets

include("errors.jl")
include("protocol.jl")
include("transports/transport.jl")
include("transports/stdio.jl")
include("transports/pipe.jl")
include("content.jl")
include("naming.jl")
include("config.jl")
include("oauth/oauth.jl")
include("transports/streamable_http.jl")
include("client.jl")

export McpError, McpConnectionClosedError, McpTimeoutError, McpAbortError,
       JSON_RPC_PARSE_ERROR, JSON_RPC_INVALID_REQUEST, JSON_RPC_METHOD_NOT_FOUND,
       JSON_RPC_INVALID_PARAMS, JSON_RPC_INTERNAL_ERROR,
       LATEST_PROTOCOL_VERSION, SUPPORTED_PROTOCOL_VERSIONS,
       AbstractTransport, TransportEvents, SendOptions, StdioTransport,
       PipeTransport, StreamableHttpTransport,
       McpClient, McpClientOptions, McpRequestOptions,
       connect!, request, notify, ping, close!, connection_state, server_info,
       server_capabilities, instructions, negotiated_protocol_version,
       set_request_handler!, on_notification, on_error, on_close,
       list_tools, list_resources, list_resources_page, list_resource_templates,
       list_resource_templates_page, read_resource, list_prompts, get_prompt, call_tool,
       stderr_text,
       McpTextContent, McpImageContent,
       to_llm_content, limit_mcp_content, MCP_OUTPUT_MAX_BYTES, McpOutputSaver,
       create_mcp_result_schema, to_mcp_model_content, McpModelContentOptions, mcp_server_summary,
       create_mcp_tool_name, mcp_namespace, normalize_mcp_input_schema,
       validate_server_config, ValidatedServerConfig, is_valid,
       OAuthClientProvider, TokenStorage, MemoryTokenStorage, StaticTokenStorage, get_tokens, set_tokens!, clear_tokens!, token_expired,
       OAuthTokens, authorization_url, complete_authorization!, wait_for_callback,
       discover_authorization_server, register_client, refresh_tokens!,
       current_headers, auth_required_error, OAuthRequiredError,
       StaticAuthProvider, DynamicAuthProvider

# Documented public bindings.

@doc "Abstract transport for MCP JSON-RPC messages." AbstractTransport
@doc "Listeners and close state shared by all transports." TransportEvents
@doc "Latest MCP protocol version implemented by this client." LATEST_PROTOCOL_VERSION
@doc "Protocol versions accepted from servers." SUPPORTED_PROTOCOL_VERSIONS
@doc "JSON-RPC parse error code." JSON_RPC_PARSE_ERROR
@doc "JSON-RPC invalid request code." JSON_RPC_INVALID_REQUEST
@doc "JSON-RPC method-not-found code." JSON_RPC_METHOD_NOT_FOUND
@doc "JSON-RPC invalid-params code." JSON_RPC_INVALID_PARAMS
@doc "JSON-RPC internal error code." JSON_RPC_INTERNAL_ERROR
@doc "MCP client state, pending requests, and request handlers." McpClient
@doc "Client identity, capabilities, protocol version, and default timeout." McpClientOptions
@doc "Per-request timeout, progress callback, and abort signal." McpRequestOptions
@doc "Model-facing text block produced by content conversion." McpTextContent
@doc "Model-facing base64 image block produced by content conversion." McpImageContent
@doc "Maximum model-facing text bytes before middle truncation (20 KiB)." MCP_OUTPUT_MAX_BYTES
@doc "Storage interface for OAuth tokens." TokenStorage
@doc "In-process OAuth token storage." MemoryTokenStorage
@doc "Read-only OAuth token storage." StaticTokenStorage
@doc "Access/refresh token set with expiry and scope." OAuthTokens
@doc "OAuth authorization required; may carry an authorization URL." OAuthRequiredError
@doc "OAuth client provider for one MCP server." OAuthClientProvider
@doc "Static header auth provider." StaticAuthProvider
@doc "Callback-based dynamic header auth provider." DynamicAuthProvider
@doc "Validated `mcpServers` entry." ValidatedServerConfig
@doc "Whether a validated server config is usable." is_valid
@doc "Connect a client to a transport and perform MCP initialization." connect!
@doc "Client connection state." connection_state
@doc "Server implementation info after initialization." server_info
@doc "Server capabilities after initialization." server_capabilities
@doc "Server instructions after initialization." instructions
@doc "Negotiated MCP protocol version." negotiated_protocol_version
@doc "Send a request and wait for its result." request
@doc "Send a JSON-RPC notification." notify
@doc "Send a ping request." ping
@doc "Close the client or transport." close!
@doc "Register a handler for server-initiated requests." set_request_handler!
@doc "Listen for a JSON-RPC notification method." on_notification
@doc "Listen for client and transport errors." on_error
@doc "Listen for client close." on_close
@doc "List all tools, following pagination." list_tools
@doc "List all resources, following pagination." list_resources
@doc "List one page of resources." list_resources_page
@doc "List all resource templates, following pagination." list_resource_templates
@doc "List one page of resource templates." list_resource_templates_page
@doc "Read one resource by URI." read_resource
@doc "List all prompts, following pagination." list_prompts
@doc "Get one prompt with optional arguments." get_prompt
@doc "Call a tool and return its content and structured result." call_tool
@doc "Stored OAuth tokens." get_tokens
@doc "Store OAuth tokens." set_tokens!
@doc "Remove stored OAuth tokens." clear_tokens!
@doc "Whether stored tokens are expired or near expiry." token_expired
@doc "Headers for an auth provider, refreshing OAuth when needed." current_headers
@doc "OAuth authorization-required error for a provider." auth_required_error
@doc "Wait for one OAuth loopback callback on a local port." wait_for_callback

end # module PiMCP
