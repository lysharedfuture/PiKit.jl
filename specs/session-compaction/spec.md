# session-compaction

## Purpose

定义会话 v3 的持久化格式、容错读取、上下文重建、fork 语义，以及 token 估算、压缩与溢出恢复。目标是让一期写出的会话可被 pi 读取，同时能读取 pi 会话与未知 entry，并在上下文超限时恢复运行。

## Requirements

### Requirement: Session v3 persistence

SessionManager SHALL 写入 header `{"type":"session","version":3,"id":...,"timestamp":...,"cwd":...}` 与带 `id`/`parentId`/`timestamp` 的 entry；2B MUST 可写 `session`、`message`、`model_change`、`thinking_level_change`、`compaction`、`context_edit`、`custom_message`、`session_info`；entry id MUST 为 8 位小写 hex（冲突时重试，空间耗尽退化为完整 UUID），时间戳 MUST 为 ISO8601 UTC 毫秒；`stop_reason="pending"` 的消息 MUST NOT 写入。`error`、`aborted` 与 `length` 的 assistant 消息 MUST 写入，供恢复与 UI 读取；溢出恢复 MUST 为失败 assistant 及其每个相关 `toolResult` 追加 `context_edit{targetId, replacement:null}`，MUST NOT 删除或跳过已写 entry。

#### Scenario: Session header and entries round-trip

- **WHEN** 创建会话并追加 user/assistant/toolResult 条目后重新加载
- **THEN** header 与所有已知 entry 的字段值保持不变

#### Scenario: Pending assistant is rejected

- **WHEN** 尝试持久化 `stop_reason="pending"` 的 assistant 消息
- **THEN** 写入被拒绝，会话文件不变

#### Scenario: Unknown entry is preserved read-only

- **WHEN** 加载含未知 `type` 的会话
- **THEN** 该行解析为 `UnknownEntry` 并保留 id/parentId/timestamp，重写时不输出该 entry

#### Scenario: Failed assistant is persisted

- **WHEN** 模型返回 `stop_reason="error"` 或 `"aborted"`
- **THEN** 该 assistant 消息作为 `message` entry 写入会话，重载后仍存在

#### Scenario: Overflow recovery appends explicit exclusions

- **WHEN** 上下文溢出的失败 assistant 及其 toolResult 已写入后执行溢出恢复
- **THEN** 该 assistant 与每个相关 toolResult 各追加一条 `context_edit`（`replacement=null`），重建上下文不包含它们

### Requirement: Tolerant session loading

`load_session` SHALL 要求首行是 session header，跳过无法解析的畸形行；当文件末尾缺少换行且末行可解析时 MUST 补写换行；已知 entry MUST 保留未识别键到 `extra`。

#### Scenario: Malformed line is skipped

- **WHEN** 会话中夹有一行非法 JSON
- **THEN** 加载继续，其余 entry 完整

#### Scenario: Missing trailing newline is repaired

- **WHEN** 文件最后一个 entry 完整但缺少换行
- **THEN** 加载成功并追加换行

#### Scenario: Unknown keys survive fork

- **WHEN** compaction entry 含 `details`/`fromHook`/`usage` 等未建模键并执行 fork
- **THEN** 新会话中的该 entry 仍含这些键

### Requirement: Context rebuild with compaction and context_edit

`build_context` SHALL 从 leaf 回溯到 root；若路径含 compaction，MUST 以最新一条的 `systemMessage`（存在时）为首条 system 消息，保留 `firstKeptEntryId` 到该 compaction 之间的非 system 消息，再加上 compaction 之后的消息。`context_edit` MUST 按目标 entry 生效，同一目标的多次编辑 MUST 取路径上最后一条；`replacement=null` MUST 只排除目标 entry，MUST NOT 隐式排除其 `toolResult`；`replacement.content` MUST 只替换该消息的 `content`，角色、`toolCallId`、`toolName`、`timestamp` 等元数据 MUST 保持不变。`custom_message` entry MUST 投影为模型可见的 `UserMessage`，其 `content` 经字符串/数组归一后使用；`customType`、`display`、`details` MUST NOT 发送给模型。

#### Scenario: Compaction rebuilds a shorter context

- **WHEN** 会话在两条消息之间插入 compaction
- **THEN** 重建上下文从 summary system 消息开始，且只保留切点之后的消息

#### Scenario: Null edit removes only its target

- **WHEN** 会话只有一条 `context_edit` 指向 assistant 且 `replacement=null`
- **THEN** 该 assistant 不出现在重建上下文中，其 `toolResult` 仍保留

#### Scenario: Recovery excludes assistant and tool results explicitly

- **WHEN** 恢复流程为失败 assistant 及其 toolResult 各追加一条 null 编辑
- **THEN** 两者都不出现在重建上下文中

#### Scenario: Non-null replacement changes content only

- **WHEN** `context_edit` 的目标是 assistant，`replacement.content` 为字符串 `"redacted"`
- **THEN** 重建上下文中的该消息内容为单个 `text` 块 `"redacted"`，消息角色与时间戳不变

#### Scenario: Latest edit wins

- **WHEN** 同一目标先被 `replacement=null` 后又被非空内容编辑
- **THEN** 重建上下文使用最后一条编辑的结果

#### Scenario: Custom message edit changes projected content

- **WHEN** `context_edit` 的目标是 `custom_message`，`replacement.content` 为字符串 `"updated"`
- **THEN** 重建上下文中该 custom message 投影为 `UserMessage`，内容为 `"updated"`，`customType`/`display`/`details` 不出现

### Requirement: Session discovery and fork

`list_sessions` SHALL 按 mtime 倒序返回；`find_session` MUST 支持完整路径、完整 id 与唯一前缀；`fork_session` MUST 复制 active branch 到新文件、重写 id/parentId、在 header 记录 `parentSession`，并 MUST 重映射 compaction 的 `firstKeptEntryId`，目标不在复制范围时丢弃该 compaction 并保留全部消息。

#### Scenario: Fork copies the active branch

- **WHEN** 对某个 entry 执行 fork
- **THEN** 新会话只含从 root 到该 entry 的路径，父子链连续

#### Scenario: Compaction remap is dropped when out of range

- **WHEN** fork 范围不包含 compaction 的 `firstKeptEntryId`
- **THEN** 新会话不写该 compaction，历史消息全部保留

#### Scenario: Session lookup by prefix

- **WHEN** 使用唯一 id 前缀查找会话
- **THEN** 返回对应会话路径

### Requirement: Session location and naming

`session_root()` SHALL 依次取 `--session-dir`、`PIKIT_SESSION_DIR`、`~/.pikit/agent/sessions`；cwd 目录名 MUST 按 `--<cwd>` 的规则将 `/`、`\`、`:` 替换为 `-` 后加 `--`；文件名 MUST 为 `<yyyy-mm-ddTHH-MM-SS>_<uuid>.jsonl`（时间戳冒号替换为 `-`）；`--no-session` MUST 使用内存会话且不创建文件。

#### Scenario: Cwd directory encoding

- **WHEN** 会话 cwd 为 `/home/u/proj`
- **THEN** 会话位于 `--home-u-proj--` 子目录下

#### Scenario: Session directory override

- **WHEN** 传入 `--session-dir /tmp/sessions`
- **THEN** 新会话文件创建在 `/tmp/sessions` 下

#### Scenario: In-memory session writes nothing

- **WHEN** 使用 `--no-session`
- **THEN** 消息仍可读写于内存 manager，但磁盘上没有会话文件

### Requirement: Token estimation and compaction

`estimate_tokens` SHALL 按字符数除以 4 向上取整估算，并对 system/sections/tools、assistant 内容、工具结果、bash 输出、summary 与图片（4800 字符）分别计数；压缩 MUST 在 `context_tokens > context_window - reserve_tokens` 时触发；切点 MUST 落在 user/assistant/bashExecution/custom，且切开一轮时回退到该轮 user 起始。

#### Scenario: Usage anchor avoids full re-estimation

- **WHEN** 最后一条有效 assistant 带有 usage
- **THEN** 只对其后的消息做 chars/4 估算

#### Scenario: Compaction writes a summary entry

- **WHEN** 摘要请求以 `stop` 成功结束
- **THEN** 追加含 `summary`、`firstKeptEntryId`、`tokensBefore`、`systemMessage` 与 `usage` 的 compaction entry

#### Scenario: Failed summary writes nothing

- **WHEN** 摘要请求失败、中止或被长度截断
- **THEN** 不写 compaction entry，并发出带 `errorMessage` 或 `aborted=true` 的 `compaction_end`

### Requirement: Overflow recovery

溢出恢复 SHALL 在一次运行中最多执行一次：命中 `is_context_overflow` 后 MUST 移除失败 assistant、压缩一次并重试该轮；若响应成功但超过窗口则压缩并保留该响应；随后发送 `compaction_start{reason="overflow"}` 与对应结束事件。

#### Scenario: Overflow triggers compaction and retry

- **WHEN** 首次请求返回 `prompt is too long`
- **THEN** 发出溢出压缩事件，压缩后重试并成功写入正常 assistant

#### Scenario: Only one recovery per run

- **WHEN** 同一次运行再次发生溢出
- **THEN** 不再自动恢复，按错误结束

### Requirement: Custom message session entry

`SessionManager` MUST 支持 `custom_message` entry：字段 MUST 包含 `type="custom_message"`、`id`、`parentId`、`timestamp`、`customType`、`content`（字符串或 text/image 内容数组）、`display`（Bool），并 MAY 包含 `details`。`append_custom_message!` MUST 写入该 entry 并前进 leaf；未知字段 MUST 进入 `extra`。该 entry MUST 参与 fork、路径回溯与上下文重建；2B 不要求扩展系统生成 custom message，扩展生成留到 3B。

#### Scenario: Custom message round-trips

- **WHEN** 追加带 `details` 的 `custom_message` 并重新加载
- **THEN** `customType`、`content`、`display`、`details` 与未知字段保持不变

#### Scenario: Custom message projects to a user message

- **WHEN** 重建上下文包含 `custom_message`
- **THEN** 模型可见消息为 `UserMessage`，内容与 entry content 一致

#### Scenario: Fork preserves custom message

- **WHEN** 在 custom message 之后 fork 会话
- **THEN** 新分支包含同内容的 custom entry，且 id/parentId 按 fork 重写

### Requirement: Append-only context edit API

`append_context_edit!` MUST 校验目标存在、位于当前分支且其类型为 `message` 的 user/assistant/toolResult，或 `custom_message`；`replacement` MUST 为 `nothing` 或包含 `content` 的对象，`content` MUST 为字符串或 text/image 内容数组。`assistant`/`toolResult` 的字符串替换 MUST 规范化为单元素 text 内容数组；`custom_message` 的字符串替换 MUST 保留字符串形式，并在投影时归一。非法目标或形状 MUST 报错且不写入；编辑 MUST NOT 修改目标 entry 的 `customType`、`display`、`details`、`toolCallId`、`toolName`、`timestamp`。

#### Scenario: Off-branch target is rejected

- **WHEN** 目标 entry 不在当前分支
- **THEN** `append_context_edit!` 报错且会话不变

#### Scenario: Non-editable target is rejected

- **WHEN** 目标是 `model_change`、`compaction` 或其他不贡献模型内容的 entry
- **THEN** `append_context_edit!` 报错且会话不变

#### Scenario: Custom message target is editable

- **WHEN** 目标为当前分支上的 `custom_message`
- **THEN** 编辑被追加，`customType`/`display`/`details` 保持不变

### Requirement: Failed attempt exclusion

当重试或溢出恢复决定排除失败 assistant 时，PiKit MUST 为 assistant entry 与其每个 `toolCall` 对应的 `toolResult` entry 分别追加 `context_edit{replacement:null}`；MUST NOT 依赖 `build_context` 的隐式推导。重复追加同一目标的 null 编辑 MUST 幂等；无法找到对应 entry 的 toolResult MUST 报告错误而不是静默跳过。

#### Scenario: Associated tool results are excluded

- **WHEN** 失败 assistant 含两个 tool call，且两个 toolResult 都在会话中
- **THEN** 追加三条 null 编辑（assistant + 两个 toolResult）

#### Scenario: Repeated exclusion is idempotent

- **WHEN** 同一 assistant 的恢复被重跑
- **THEN** 不重复追加已存在的 null 编辑
