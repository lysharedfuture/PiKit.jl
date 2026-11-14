# provider-openai-responses

## Purpose

实现 OpenAI Responses API 的请求翻译与流事件映射，复用现有 `AssistantMessageEvent` 协议，并支持 reasoning、工具调用、prompt cache 与错误分类。

## Requirements

### Requirement: Request translation

适配器 MUST 以 `POST {base_url}/responses` 发送 JSON，`stream=true`、`store=false`，且 MUST NOT 依赖 `previous_response_id` 或 provider 侧会话续接。系统消息 MUST 映射为 `instructions`（支持中途 system 时 MAY 映射为 `message role="system"`）；user/assistant/toolResult MUST 映射为 `input` 项，工具调用为 `function_call`、结果为 `function_call_output`。`max_output_tokens` MUST 不低于 16；`prompt_cache_key` MUST 使用 `session_id` 且长度不超过 64；`cache_retention=:long` MUST 映射为 provider 支持的 `prompt_cache_retention`/`prompt_cache_options`。请求 MUST NOT 发送 `PiKit` 私有字段。

#### Scenario: Tool round-trip is replayable

- **WHEN** 上下文中含 assistant 的 `function_call` 与对应 `toolResult`
- **THEN** 请求体含同一 `call_id` 的 `function_call` 与 `function_call_output` 项，顺序与 transcript 一致

#### Scenario: Minimum output tokens

- **WHEN** `maxTokens` 小于 16
- **THEN** 请求体 `max_output_tokens` 为 16

#### Scenario: Long cache maps to retention

- **WHEN** `cache_retention=:long` 且模型 compat 支持长缓存
- **THEN** 请求体包含 provider 支持的 retention 字段，不发送不支持的字段

### Requirement: Stream event mapping

适配器 MUST 把 Responses SSE 事件映射为 `start`、`text_*`、`thinking_*`、`toolcall_*`、`done`/`error`。`response.output_item.added/done` MUST 建立内容索引；文本与函数参数增量 MUST 逐个转发；`response.completed`/`response.incomplete` MUST 生成最终 assistant 消息与 stop reason；`response.failed` MUST 生成 `error` 与 `errorMessage`。工具参数 MUST 在结束时解析为对象，非法 JSON MUST 走既有 salvage/错误路径。

#### Scenario: Text and tool call in one response

- **WHEN** 服务端流含文本增量后接一个函数调用
- **THEN** 事件顺序为先文本 start/delta/end，再 toolcall start/delta/end，最后 done

#### Scenario: Failed response becomes error event

- **WHEN** 流返回 `response.failed`
- **THEN** 终止事件为 `error`，`stop_reason="error"` 且包含服务端消息

### Requirement: Usage, cost, and retry

`response.completed` 的 usage MUST 映射为 `Usage`（输入、输出、reasoning、cache read/write）并按模型成本计算；非 2xx MUST 按状态码分类，可重试错误 MUST 在首事件前按既有退避重试；响应已开始后 MUST NOT 重试。

#### Scenario: Cached tokens are separated

- **WHEN** usage 含 `input_tokens_details.cached_tokens`
- **THEN** `Usage.cache_read` 记录该值且 `input` 不重复计入

#### Scenario: Retry only before first event

- **WHEN** 服务端在发送首个事件后断开
- **THEN** 不重新发送请求，流以 `error` 结束
