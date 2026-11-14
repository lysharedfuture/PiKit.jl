# provider-mistral-conversations

## Purpose

实现 Mistral 会话式 chat completions：请求体方言、工具调用 ID 约束、reasoning 内容与流式增量映射。

## Requirements

### Requirement: Request dialect

适配器 MUST 以 `POST {base_url}/v1/chat/completions` 发送 `stream=true`，认证使用 `Authorization: Bearer` 与 `MISTRAL_API_KEY`。系统消息、user/assistant、toolResult MUST 映射为 Mistral messages；工具定义 MUST 映射为 `tools`（function 形状）；`tool_choice` MUST 支持 `auto`/`none`/`any`/`required` 与具名函数。`promptMode="reasoning"` 与 `reasoningEffort` MUST 只在模型声明支持时发送。

#### Scenario: Named tool choice is preserved

- **WHEN** 调用方指定具名函数
- **THEN** 请求体 `tool_choice` 为对应 function 对象

#### Scenario: Unsupported reasoning fields omitted

- **WHEN** 模型不支持 reasoning
- **THEN** 请求体不含 `prompt_mode` 或 `reasoning_effort`

### Requirement: Tool call ID normalization

Mistral 工具调用 ID MUST 为 9 个字符。适配器 MUST 为每个新调用生成/截断为 9 字符并在该轮内保持映射稳定；工具结果回传 MUST 使用同一 ID。不同调用的截断结果冲突时 MUST 追加确定性后缀重新生成，MUST NOT 复用另一调用的 ID。

#### Scenario: Long provider ID is normalized consistently

- **WHEN** 上游返回 20 字符调用 ID
- **THEN** 请求与后续 tool 结果使用同一 9 字符 ID

#### Scenario: Normalized collision is resolved

- **WHEN** 两个调用截断后相同
- **THEN** 第二个 ID 带确定性后缀，二者不相等

### Requirement: Stream mapping and errors

SSE 的 `data: [DONE]` MUST 终止流；文本、thinking 与工具调用增量 MUST 映射为规范化事件；`finish_reason` MUST 映射 stop reason；usage MUST 映射 token 与成本。非 2xx MUST 截断错误体到 4000 字符并分类重试；重试只允许在首事件前。

#### Scenario: DONE terminates cleanly

- **WHEN** 收到 `[DONE]`
- **THEN** 流以 `done` 结束，不产生错误事件

#### Scenario: Error body is bounded

- **WHEN** 服务端返回超长错误文本
- **THEN** `errorMessage` 截断到上限，状态码保留
