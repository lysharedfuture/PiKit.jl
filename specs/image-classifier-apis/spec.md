# image-classifier-apis

## Purpose

定义非 chat 模型的两类 API：OpenRouter 图片生成与结构化分类（OpenAI Decisions、llama.cpp），复用统一模型/usage/成本形状。

## Requirements

### Requirement: Image generation

`openrouter-images` MUST 以非流式 `POST {base_url}/chat/completions` 发送 `modalities`（仅图片或图片+文本），输入文本与图片 MUST 映射为 content parts（图片为 data URL）。响应 MUST 把 `message.images[].image_url` 的 data URL 解析为 `ImageContent`，保留 MIME 与 base64；缺失/非法 URL MUST 生成 `error` 结果而不是空输出。usage/cost MUST 按图片模型计算。

#### Scenario: Data URL becomes ImageContent

- **WHEN** 响应含 `data:image/png;base64,...`
- **THEN** 输出含对应 MIME 与数据的 `ImageContent`

#### Scenario: Missing image is an error

- **WHEN** 响应 choices 无 `images`
- **THEN** `stop_reason="error"` 且 `errorMessage` 说明无输出

### Requirement: Classifier API shape

`ClassifierContext` MUST 含 `state`（JSON 对象）、可选 `images` 与 `questions`；问题类型 MUST 支持 `choice`（criteria 映射）、`score`（levels）与 `bool`（true/false 含义）。结果 MUST 为按问题名索引的答案，含概率/置信度；usage/cost MUST 在服务端报告时填充。

#### Scenario: Choice probabilities sum to one

- **WHEN** 服务端返回 choice 的 token 概率
- **THEN** 答案的 `probabilities` 归一化且 `confidence` 为选中项概率

#### Scenario: Bool criteria are included

- **WHEN** bool 问题提供 true/false 含义
- **THEN** 请求说明中包含两种含义，答案概率对应 true

### Requirement: OpenAI Decisions adapter

`openai-decisions` MUST 请求 `POST {base_url}/decisions`，body 含 `model`、`input` 与 `questions`；`input` 无图片时为 state JSON 文本，有图片时为单条 user 消息（`input_text` + `input_image` data URL）。问题类型 MUST 映射 `choice→choice`、`score→score`、`bool→predicate`，predicate 的 true/false 含义 MUST 拼入 instructions。单次请求 MUST NOT 超过 128 张图片；ChatGPT OAuth token MUST 被拒绝。

#### Scenario: Too many images is rejected

- **WHEN** 传入 129 张图片
- **THEN** 调用返回错误，不发出请求

#### Scenario: OAuth token is rejected

- **WHEN** 使用非 API key 凭据
- **THEN** 调用返回明确认证错误

### Requirement: llama.cpp classifier adapter

`llama-cpp-classify` MUST 使用 llama-server 的 `/tokenize`、`/apply-template` 与 `/completion`（`n_predict=1`、pre-sampling `n_probs`）。每个问题 MUST 映射为单 token 标签（choice 字母、score 数字、bool Yes/No），答案 MUST 为标签 token 概率的 softmax；标签不在返回的前 `n_probs` 时 MUST 加深读取，最终缺失 MUST 报错。

#### Scenario: Missing label escalates readout

- **WHEN** 首次 `n_probs` 不含某标签
- **THEN** 以更大 `n_probs` 重试，仍缺失则报错

#### Scenario: Thinking is disabled

- **WHEN** 构建 chat prompt
- **THEN** 模板应用时关闭 thinking
