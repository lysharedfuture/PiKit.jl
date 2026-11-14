# provider-bedrock

## Purpose

实现 Amazon Bedrock `ConverseStream`：SigV4 签名、二进制 event-stream 解析、工具与缓存点映射，以及 AWS 凭证/区域解析。

## Requirements

### Requirement: SigV4 signing and credentials

Bedrock 请求 MUST 使用 SigV4 签名（`bedrock` service、`AWS4-HMAC-SHA256`），区域 MUST 依次取 options、`AWS_REGION`/`AWS_DEFAULT_REGION`、模型 URL 区域、`us-east-1`。凭证 MUST 支持 `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`/`AWS_SESSION_TOKEN` 与共享凭证文件（`~/.aws/credentials`，`AWS_PROFILE`）；设置 `AWS_BEARER_TOKEN_BEDROCK` 时 MUST 改用 `Authorization: Bearer` 而不再做 SigV4。`AWS_BEDROCK_SKIP_AUTH=1` MUST 只用于自定义端点。缺少凭证 MUST 在发请求前报错。

#### Scenario: Signature covers body and headers

- **WHEN** 发送 ConverseStream 请求
- **THEN** `Authorization` 的 signed headers 包含 `host`、`x-amz-date` 与 payload hash，body hash 与实际字节一致

#### Scenario: Missing credentials fail fast

- **WHEN** 未设置任何可用凭证且未跳过认证
- **THEN** 调用返回认证错误，不发出未签名请求

### Requirement: Binary event-stream decoding

响应 MUST 按 AWS event-stream 帧解析：校验总长/prelude CRC 与消息 CRC（CRC32 IEEE），读取 headers（`:event-type`、`:message-type`、`:exception-type`），把 `chunk` 事件映射为内容增量，`messageStop` 映射为 stop reason，`metadata` 映射 usage。截断或 CRC 错误的帧 MUST 终止流并报错，MUST NOT 继续消费。

#### Scenario: Content block events map to text deltas

- **WHEN** 流含 `contentBlockDelta` 的 text delta
- **THEN** 输出一个 `text_delta` 事件

#### Scenario: Corrupt frame terminates stream

- **WHEN** 帧 CRC 不匹配
- **THEN** 流以 `error` 结束，错误说明帧校验失败

### Requirement: Messages, tools, and cache points

transcript MUST 映射为 Converse `messages`（user/assistant，toolUse/toolResult）与 `system`；工具映射为 `toolConfig.tools` 与 `toolChoice`。`cache_retention=:long` MUST 为支持的模型在 system/messages/tools 末尾加 `cachePoint` 并设置 `ttl` 为 1 小时；`:short` 使用默认 cache point；`:none` MUST 不加。模型不支持缓存时 MUST 不加并记录降级。

#### Scenario: Long cache sets TTL

- **WHEN** `cache_retention=:long` 且模型支持缓存
- **THEN** 请求含 `cachePoint` 且 `ttl` 为 1 小时

#### Scenario: Tool result maps to toolResult block

- **WHEN** transcript 含工具结果
- **THEN** 请求的 user 消息含对应 `toolResult` 块与 `toolUseId`
