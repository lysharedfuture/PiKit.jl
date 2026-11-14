# provider-google

## Purpose

实现 Google Generative AI 与 Google Vertex 的 `streamGenerateContent` 请求/流映射，覆盖 contents/parts、函数调用、thinking 与两种认证/端点形态。

## Requirements

### Requirement: Generative AI and Vertex endpoints

`google-generative-ai` MUST 请求 `{base_url}/models/{model}:streamGenerateContent?alt=sse`，使用 API key（`GEMINI_API_KEY`/`GOOGLE_API_KEY` 或显式 key）。`google-vertex` MUST 请求 `https://{location}-aiplatform.googleapis.com/v1/projects/{project}/locations/{location}/publishers/google/models/{model}:streamGenerateContent?alt=sse`，使用 Bearer access token；project/location MUST 来自 options 或 `GOOGLE_CLOUD_PROJECT`/`GCLOUD_PROJECT`/`GOOGLE_CLOUD_LOCATION`。自定义 `base_url` MUST 优先于默认端点。

#### Scenario: Vertex requires project and location

- **WHEN** 缺少 project 或 location
- **THEN** 调用返回明确错误，不发出请求

#### Scenario: Vertex API key bypasses ADC

- **WHEN** 提供显式 API key
- **THEN** 使用 API key 认证，不读取 `GOOGLE_APPLICATION_CREDENTIALS`

### Requirement: Content and tool mapping

系统消息 MUST 映射为 `systemInstruction`；user/assistant 映射为 `contents` 的 `user`/`model` 角色；文本、图片（`inlineData`）、函数调用（`functionCall`）与函数结果（`functionResponse`）MUST 保序；工具定义映射为 `functionDeclarations`；`tool_choice=:any`/`:none`/`:auto` MUST 映射为 `toolConfig.functionCallingConfig.mode`。thinking 预算或 level MUST 映射为 `thinkingConfig`；模型不支持时必须省略而不是报错。

#### Scenario: Function response pairs with call

- **WHEN** transcript 含工具调用与结果
- **THEN** 请求中 `functionCall` 与 `functionResponse` 的 name/id 对应，顺序一致

#### Scenario: Unsupported thinking is omitted

- **WHEN** 模型不支持 thinking 配置
- **THEN** 请求体不含 `thinkingConfig`

### Requirement: Stream mapping and thought signatures

SSE chunk MUST 累积为 assistant 内容块并发出规范化事件；`thought` part MUST 映射为 thinking 内容并保留 `thoughtSignature` 以便后续回放；`finishReason` MUST 映射为 stop reason（含安全/长度/工具）；usage MUST 映射 token 与成本。流内错误 MUST 终止为 `error`。

#### Scenario: Thought signature round-trips

- **WHEN** chunk 含带 `thoughtSignature` 的 thinking part
- **THEN** 保存的 assistant 消息保留该签名字段，后续请求原样回传

#### Scenario: Tool finish maps to toolUse

- **WHEN** `finishReason` 表示函数调用
- **THEN** 最终 `stop_reason="toolUse"`
