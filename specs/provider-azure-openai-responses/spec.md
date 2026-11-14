# provider-azure-openai-responses

## Purpose

在 Azure OpenAI 的部署与认证模型下复用 Responses 请求/事件语义，避免把 Azure 当作 OpenAI 直连。

## Requirements

### Requirement: Azure endpoint and deployment resolution

适配器 MUST 从 `AZURE_OPENAI_ENDPOINT` 或 `model.base_url` 解析资源端点，从 `AZURE_OPENAI_DEPLOYMENT`、模型 `id` 或 options 解析 deployment，从 `AZURE_OPENAI_API_VERSION` 或 options 解析 api-version。URL MUST 形如 `{endpoint}/openai/deployments/{deployment}/responses?api-version=...`；MUST NOT 使用 `/v1/responses` 路径。认证 MUST 使用 `api-key` 头；缺少端点和 api-version MUST 在发请求前报错。

#### Scenario: Deployment URL is used

- **WHEN** 配置 endpoint、deployment 与 api-version
- **THEN** 请求 URL 含 `/openai/deployments/{deployment}/responses` 与 `api-version`

#### Scenario: Missing api-version fails fast

- **WHEN** 未配置 api-version
- **THEN** 调用返回错误，不发出 HTTP 请求

### Requirement: Shared Responses semantics

请求体与流事件映射 MUST 与 `provider-openai-responses` 一致，包括 `store=false`、`max_output_tokens >= 16`、工具调用/结果映射、cache retention 与 usage。Azure 不支持的字段 MUST 省略或按 compat 降级，MUST NOT 发送导致 400 的 provider 私有字段。

#### Scenario: Tool mapping matches OpenAI

- **WHEN** 同一 transcript 分别发送给 OpenAI 与 Azure
- **THEN** 除 URL、认证与 deployment 外，请求体语义一致

#### Scenario: Unsupported cache field is omitted

- **WHEN** Azure 部署不支持长缓存 retention 字段
- **THEN** 请求体省略该字段并在 debug 日志记录降级，不中断请求
