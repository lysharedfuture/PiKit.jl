# oauth-login

## Purpose

定义 Anthropic 与 OpenAI ChatGPT 的 OAuth 登录、凭据持久化、刷新与 CLI 行为，使订阅账号可用于对应 Provider，同时保持凭据不进入日志与协议输出。

## Requirements

### Requirement: OAuth authorization flow

登录 MUST 使用 Authorization Code + PKCE（S256）：verifier MUST 为至少 32 字节随机值的 base64url，challenge MUST 为 verifier 的 SHA-256 base64url，并 MUST 带随机 `state`。Anthropic 与 OpenAI ChatGPT MUST 使用各自 authorize/token 端点、client id 与 scopes。回调 MUST 优先监听 loopback（端口占用时 Anthropic MAY 换端口；OpenAI 固定端口冲突 MUST 报错），并 MUST 支持粘贴完整回调 URL 或 `code#state`。

#### Scenario: State mismatch is rejected

- **WHEN** 回调 `state` 与本次登录不一致
- **THEN** 登录失败，不交换 token

#### Scenario: Paste fallback works

- **WHEN** loopback 不可达但用户粘贴回调 URL
- **THEN** 解析 code/state 并完成交换

### Requirement: Credential storage and refresh

凭据 MUST 以 `$PIKIT_AGENT_DIR/auth.json`（默认 `~/.pikit/agent/auth.json`）为规范写入路径，并 MUST 兼容一期已读取的 `~/.pikit/auth.json`、`$PIKIT_AGENT_DIR/../auth.json` 等候选路径（存在多个时按一期顺序取第一个可解析文件）。文件为 provider id 到 `{type:"api_key"|"oauth", ...}` 的对象；创建时权限 MUST 为 `0600`。写入 MUST 通过按 provider 串行化的 read-modify-write（跨进程文件锁）完成；OAuth 凭据 MUST 含 `refresh`/`access`/`expires`。请求前若 token 过期或临近过期，MUST 在写锁内刷新并持久化，MUST NOT 并发双重刷新。刷新失败 MUST 返回需要重新登录的错误，MUST NOT 清空原凭据。

#### Scenario: Expired token refreshes once

- **WHEN** 两个并发请求发现同一过期 token
- **THEN** 只发生一次刷新，两个请求使用同一新 token

#### Scenario: File permissions

- **WHEN** 首次创建 `auth.json`
- **THEN** 文件权限为 `0600`

### Requirement: Auth CLI

`PiKit` MUST 提供 `pikit auth login <provider>`、`pikit auth status [provider]`、`pikit auth logout <provider>`。`login` MUST 打印授权 URL 并等待回调/粘贴；非交互环境且无回调能力时 MUST 失败并提示可用的粘贴方式。`status` MUST 只显示 provider、凭据类型与过期时间，MUST NOT 显示 token。`logout` MUST 删除对应凭据并保留其他 provider。

#### Scenario: Status hides secrets

- **WHEN** 执行 `pikit auth status`
- **THEN** 输出不含 access/refresh token 或 API key

#### Scenario: Logout is scoped

- **WHEN** 已登录两个 provider 后注销其中一个
- **THEN** 另一个凭据保持不变

### Requirement: Token use and redaction

OAuth 凭据 MUST 由对应 Provider 映射为上游要求的认证头（Anthropic 使用 Bearer 与所需 beta 头；OpenAI ChatGPT 使用 Bearer 与账号头），MUST NOT 当作 API key 发送。日志、错误消息与 RPC/JSON stdout MUST NOT 包含 token、code 或 verifier；错误只保留状态码与端点。

#### Scenario: OAuth token is not sent as api-key header

- **WHEN** 使用 Anthropic OAuth 凭据发起请求
- **THEN** 请求使用 Authorization Bearer，且不包含 `x-api-key`

#### Scenario: Debug logs are redacted

- **WHEN** 开启 debug 日志并触发一次登录失败
- **THEN** 日志不含 code/verifier/token
