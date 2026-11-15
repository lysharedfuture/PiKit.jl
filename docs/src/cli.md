# CLI

`bin/pikit [options] [prompt]`, `julia -m PiKit [options] [prompt]`, or
`PiKit.main()` from Julia. The CLI lives in `PiKit`; `PiCodingAgent` is a
library and does not export `main` or the argument-parsing helpers.

Exit codes: `0` success, `1` request/tool failure or unhandled error, `2` invalid
arguments, `130` interrupted.

## Modes

| Mode | Trigger | stdout |
|---|---|---|
| text | `-p`, `--print`, or non-TTY default | final assistant text |
| json | `--mode json` | one JSON event per line (protocol only) |
| rpc | `--mode rpc` | one JSON response/event per line (protocol only) |
| repl | TTY default | streamed text + prompts |

`--` terminates option parsing; every following token is prompt text. `@path`
reads a text file into the prompt or attaches an image (png/jpeg/gif/webp/bmp)
as base64. `@path` is rejected in RPC mode.

Non-TTY stdin is read to EOF and prepended to the prompt. Empty prompt with a
TTY starts the REPL; empty prompt without a TTY exits `0`.

## Options

| Option | Value | Notes |
|---|---|---|
| `-p`, `--print` | flag | force text mode |
| `--mode` | `text\|json\|rpc` | default: TTY → repl, else text |
| `--provider` | name | provider override |
| `--model` | `provider/id` or id | model selector |
| `--api-key` | key | overrides auth.json/catalog/env |
| `--thinking` | `off\|minimal\|low\|medium\|high\|xhigh\|max` | non-reasoning models fall back to `off` |
| `-t`, `--tools` | comma list | all `+`/`-` items modify defaults; otherwise replace |
| `-xt`, `--exclude-tools` | comma list | applied last; `*` wildcard |
| `-nbt`, `--no-builtin-tools` | flag | start with an empty default set |
| `-nt`, `--no-tools` | flag | disable every tool |
| `--skill` | path | load a skill file or directory; repeatable |
| `--no-skills` | flag | disable automatic skill discovery |
| `--mcp-login` | server | OAuth sign-in for an `mcpServers` entry |
| `-c`, `--continue` | flag | latest session in the current cwd |
| `-r`, `--resume` | flag | choose a session (TTY) or use latest |
| `--session` | path or id | load a specific session |
| `--session-id` | id | new session id; `[A-Za-z0-9._-]`, alnum ends |
| `--fork` | entry id | fork the active branch at an entry |
| `--session-dir` | dir | default `$PIKIT_SESSION_DIR` or `<agent>/sessions` |
| `--no-session` | flag | in-memory session |
| `-n`, `--name` | name | `session_info` entry |
| `--system-prompt` | text or file | replaces the default preamble |
| `--append-system-prompt` | text or file | repeatable; appended to addendum |
| `--no-context-files` | flag | skip AGENTS/CLAUDE context files |
| `-a`, `--approve` | flag | trust project `.pikit` settings |
| `-na`, `--no-approve` | flag | ignore project settings (default) |
| `--list-models` | optional search | `<provider>/<id>\t<name>` per line |
| `-v`, `--version` | flag | print version |
| `-h`, `--help` | flag | print help |

## MCP and skills

`mcpServers` in user/project settings uses the shared MCP shape:

```json
{
  "mcpServers": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem", "."],
      "timeout": 30
    },
    "docs": {
      "url": "https://example.com/mcp",
      "headers": {"Authorization": "Bearer ${DOCS_TOKEN}"}
    }
  }
}
```

`${VAR}` expansion and relative `cwd` resolution happen in the application. A
server that fails to connect is disabled and logged; it does not fail the
session. MCP tools are named `mcp__<server>__<tool>`; resources are exposed as
`list_mcp_resources`, `list_mcp_resource_templates` and `read_mcp_resource`;
prompts are available as `/mcp:prompt <server> <name> [args]` and are not
registered as tools.

Skills are discovered from `<cwd>/.pi/skills`, `<agentDir>/skills`,
`<cwd>/.agents/skills`, `~/.agents/skills`, `--skill` paths, settings sources
and enabled package `skills` directories. `SKILL.md` frontmatter supplies
`name`, `description` and optional `disable-model-invocation`; visible skills
are injected as `<available_skills>` and invoked with `/skill:<name> [args]`.
`--no-skills` disables automatic discovery. Ignore rules come from
`.gitignore`/`.git/info/exclude` (via `GitIgnore.jl`) plus `.ignore`/
`.fdignore`; npm-specific edge cases may differ.

## Authentication

```sh
pikit auth login <anthropic|openai> [--manual] [--no-browser]
pikit auth status [provider] [--json]
pikit auth logout <provider>
```

`login` prints the authorization URL and listens on the provider loopback
callback; `--manual` skips the listener and accepts a full callback URL or
`code#state`. OpenAI uses the fixed callback port `1455`; if it cannot be
bound, login fails and suggests `--manual`. Anthropic falls back to a free
loopback port. Credentials are written to `$PIKIT_AGENT_DIR/auth.json` with
mode `0600`; writes are serialized per provider across processes, and expired
OAuth tokens are refreshed once under that lock.

`status` prints only provider, credential type and expiry (or validity) and
never includes access/refresh tokens or API keys. `--json` emits the same
non-secret status. `logout` deletes only the named provider.

`$PIKIT_AGENT_DIR` defaults to `~/.pikit/agent`; v0.1 files
(`~/.pikit/auth.json`, `$PIKIT_AGENT_DIR/../auth.json`) remain readable.
OAuth client IDs and endpoints live in `PiAISDK/src/auth/oauth.jl`.

## Cache retention

| Provider | `session_id` | `cache_retention=:short` | `cache_retention=:long` |
|---|---|---|---|
| `anthropic-messages` | ignored | automatic prompt caching | `cache_control` with `ttl=1h` |
| `openai-completions` | `prompt_cache_key` | server default | not sent; unsupported is ignored |
| `openai-responses` / `azure-openai-responses` | `prompt_cache_key` | server default | `prompt_cache_retention=24h` |
| `google-generative-ai` / `google-vertex` | ignored | implicit caching | implicit caching (provider side) |
| `bedrock-converse-stream` | ignored | cache points | `cachePoint` with `ttl=1h` when `supportsCache` |
| `mistral-conversations` | `prompt_cache_key` | server default | server default |

`sampling_params` are merged after defaults; per-thinking-level maps are
applied when the model declares them. `on_response` sees the status and
headers before the body is consumed.

## Durable runtime

```sh
pikit --durable-store /var/lib/pikit/store -p "continue"
pikit --durable-store /var/lib/pikit/store --durable-read-only auth status
pikit --durable-store /var/lib/pikit/store --durable-fsync -p "write safely"
```

`--durable-store` opens the `PiDurable` JSONL store for `print`, `json`, `rpc`
and `repl`; opening resumes non-terminal tasks unless read-only. `--durable-read-only`
opens without the writer lock or resume and rejects any prompt that would run
work. `--durable-fsync` fsyncs sidecars and commit markers before publishing.
Read-only and fsync require a store path; missing paths, directories used as
files, or unwritable stores fail before starting a session and never fall back
to a non-durable run. Durable logs stay on the logging sink; JSON/RPC stdout
remains protocol-only.

## Environment

| Variable | Effect |
|---|---|
| `PIKIT_AGENT_DIR` | agent state and canonical `auth.json` directory |
| `PIKIT_LOG` | log level or per-tag levels |
| `PIKIT_LOG_FILE` | log file path |
| `PIKIT_LOG_STDERR=1` | mirror logs to stderr |
| `PIKIT_SESSION_DIR` | session base directory |
| `PIKIT_FAUX_RESPONSES` | faux provider fixture |
| `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `DEEPSEEK_API_KEY`, `GEMINI_API_KEY`, `GOOGLE_API_KEY`, `MISTRAL_API_KEY`, `OPENROUTER_API_KEY`, `AZURE_OPENAI_API_KEY` | provider keys |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, `AWS_PROFILE`, `AWS_REGION`, `AWS_DEFAULT_REGION`, `AWS_BEARER_TOKEN_BEDROCK` | Bedrock |
| `GOOGLE_CLOUD_PROJECT`, `GOOGLE_CLOUD_LOCATION`, `GOOGLE_VERTEX_ACCESS_TOKEN` | Vertex |
| `PI_OAUTH_CALLBACK_HOST` | OAuth callback bind host (default `127.0.0.1`) |

## Configuration precedence

CLI > trusted project `.pikit/settings.json` > user settings > defaults.
Context files (`AGENTS.md`, `CLAUDE.md`, overrides) are not affected by trust.
Authentication order: `--api-key`, `~/.pikit/auth.json`,
`~/.pikit/models.json` `apiKey`, provider environment variable.

## Environment

| Variable | Meaning |
|---|---|
| `PIKIT_AGENT_DIR` | agent state root (default `~/.pikit/agent`) |
| `PIKIT_SESSION_DIR` | session root |
| `PIKIT_LOG` | `info` (default), `debug`, or `tag=level,...` (tags are `ai_*`, `agent_core_*`, `coding_*`, `pikit_*`) |
| `PIKIT_LOG_FILE` | log file path |
| `PIKIT_LOG_STDERR` | `1` mirrors logs to stderr |
| `PIKIT_FAUX_RESPONSES` | JSON array of scripted faux responses |
