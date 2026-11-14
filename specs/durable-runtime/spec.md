# durable-runtime

## Purpose

定义 `PiDurable` 的持久化执行语义：JSONL 格式兼容、原子提交、会话/entry/submission/文档/任务记录、调度与崩溃恢复、工具 replay 策略、deferred 轮询，以及生成/工具/压缩内置任务。目标是让进程在任意阶段被杀死后，重新打开 store 能继续或明确失败，且外部副作用不重复。

## Requirements

### Requirement: JSONL storage format compatibility

`PiDurable` MUST 读写上游 durable JSONL format `1`：`main.jsonl` 每行是 `{"format":1,"type":"commit","seq":<n>,"writes":[...]}`；非终态任务与文档写入 `task-<id>.jsonl`/`doc-<id>.jsonl`，每行是 `{"format":1,"type":"record","seq":<n>,"ordinal":<n>,"payload":{...}}`。读取时 MUST 截断末尾不完整行（最后一个 `\n` 之后）并继续；完整行非法 MUST 视为损坏并拒绝打开，MUST NOT 静默跳过或覆盖原文件。`fsync` 选项开启时 MUST 在追加 marker 前刷盘 sidecar。

#### Scenario: Torn final line is truncated

- **WHEN** 进程在写入一行中途被杀，文件末尾没有换行
- **THEN** 重新打开时截断该不完整行，读取其余完整提交成功

#### Scenario: Malformed complete line fails open

- **WHEN** `main.jsonl` 中间存在一个语法合法但结构非法的完整 commit 行
- **THEN** 打开失败并报告文件与行号，原文件不被重写

#### Scenario: Upstream fixture opens

- **WHEN** 用 `PiDurable.JsonlStorage` 打开由上游 `pi-durable` 生成的 format 1 fixture
- **THEN** 会话、entry、任务与文档记录可读取，续跑行为一致

### Requirement: Atomic commits and publication

一次 `commit` MUST 原子写入其全部记录与文档变更：要么全部持久化，要么全部不可见。提交完成前 MUST NOT 向读路径发布状态；`deferred` 提交只允许用于进度文档（`pi.live`），且其可见窗口 MUST 受 `withinMs` 约束，崩溃可丢失。存储错误 MUST 使当前 session 进入 poisoned 状态，后续写入被拒绝，必须重新打开恢复。

#### Scenario: Crash during commit publishes nothing

- **WHEN** 在 sidecar 已写、main marker 未写时杀进程
- **THEN** 重新打开看不到该次提交的任何记录

#### Scenario: Deferred progress is lost safely

- **WHEN** 进度提交已对 watch 可见但尚未落盘时崩溃
- **THEN** 重新打开只保留最后已提交进度，任务仍从检查点恢复

#### Scenario: Storage failure poisons session

- **WHEN** sidecar 写入返回 I/O 错误
- **THEN** 当前 session 的后续 commit/调度报错，重新打开后可继续

### Requirement: Records, IDs, and forks

Store MUST 维护单调递增的 `id` 与 `seq`；conversation、entry、submission、document、task 的 ID MUST 稳定且不复用。Entry MUST 不可变；conversation MUST 支持 `parent`（fork 点）与 ownerless root。Submission MUST 支持 `requestId` 幂等：相同 `requestId` 的重试 MUST 返回原 submission，不重复入队。未知记录字段 MUST 原样保留，重写不丢失。

#### Scenario: Duplicate requestId is idempotent

- **WHEN** 用同一 `requestId` 在重启前后各提交一次
- **THEN** 只存在一个 submission，第二次返回其 ID

#### Scenario: Fork copies history without sharing entries

- **WHEN** 在 entry X 处 fork 一个 conversation
- **THEN** 新 conversation 的 parent 指向 X，后续 entry 的 ID 与原分支不同

### Requirement: Transactions and documents

文档 MUST 通过定义（kind/scope/key）声明，带 `version` 与可选 `migrate`；事务 MUST 支持同一提交内读写多个文档、读后写与本提交内可见、读取已提交版本、回滚未提交草稿。版本不匹配 MUST 重新加载或拒绝，MUST NOT 覆盖更新版本。2B MUST 提供 `pi.agent`、`pi.provider`、`pi.live`、`pi.inbox`、`pi.usage` 五个内置文档，语义与上游对应文档一致。

#### Scenario: Read-after-write within a commit

- **WHEN** 同一事务先写文档字段再读取
- **THEN** 读取返回本事务写入的值

#### Scenario: Version mismatch refuses overwrite

- **WHEN** 内存草稿基于版本 N，存储已到版本 N+1
- **THEN** 提交被拒绝并重新加载，旧值不被覆盖

### Requirement: Tasks, checkpoints, and effect sandwich

任务 MUST 是持久状态机，状态为 `pending`/`running`/`waiting`/`completing`/`terminal`。每个 phase MUST 以一次提交写入检查点或终态；外部 effect MUST 在事务外执行，顺序 MUST 为“提交意图 → 执行 effect → 提交结果或下一 phase”。终态记录 MUST 是结果凭据，包含结果、引用 entry 或失败原因；超过 `restartLimit`（默认 5）连续重启 MUST 结束任务而不是无限重跑。可睡眠任务 MUST 持久化 `until` 与检查点，重启后按同一时钟恢复。

#### Scenario: Intent then outcome

- **WHEN** 工具 phase 开始执行
- **THEN** 执行前已持久化最终参数与 replay 策略，成功或失败后另一次提交记录结果

#### Scenario: Restart limit stops a crash loop

- **WHEN** 同一任务连续 5 次在恢复后再次崩溃
- **THEN** 第 6 次不再执行，任务进入失败终态并记录原因

### Requirement: Scheduler and resume

`Harness.open` MUST 加载已提交状态；`resume()` MUST 启动调度器恢复未完成工作。调度器 MUST 串行接纳任务（可并发执行 handler），MUST NOT 让同一 conversation 的两个 run 同时写。`close()` MUST 停止调用但不写终态，重新打开后可继续。恢复 MUST 识别孤儿任务并按定义可用性进入 abort 或 orphaned 终态。

#### Scenario: kill -9 mid-generation resumes

- **WHEN** 模型请求已提交意图后进程被 `kill -9`
- **THEN** 重新打开并 `resume()` 后请求重试，原 submission 达到 `done` 或 `unanswered`

#### Scenario: Close does not fabricate outcomes

- **WHEN** 在工具执行中调用 `close()`
- **THEN** 不写入工具终态；重新打开后该工具按 replay 策略恢复

### Requirement: Tool replay policy

`PiAgentCore.Tool` MUST 暴露 `replay::Symbol`，取值为 `:never` 或 `:safe`（默认 `:never`）。工具任务 MUST 在执行前记录最终参数与策略。已有已提交结果时 MUST 复用结果而不重跑；`safe` 工具在结果未知时 MAY 重跑；`never` 工具在结果未知时 MUST NOT 重跑，MUST 以 interrupted/error 结果结束并让上层决定。嵌套调用不在 2B 范围。

#### Scenario: Never tool is not rerun after unknown outcome

- **WHEN** 一个 `replay=:never` 的写文件工具在执行中被杀，结果未提交
- **THEN** 重启后不再次执行，返回“结果未知/中断”错误

#### Scenario: Safe tool replays committed result

- **WHEN** 一个 `replay=:safe` 的只读工具已有已提交结果
- **THEN** 重启后直接复用结果，不产生第二次调用

### Requirement: Deferred response polling

当 assistant message 的 `stop_reason == "deferred"` 且带 `DeferredHandle` 时，generation 任务 MUST 持久化 handle 与 `pollAt`，按 provider 的 `fetchDeferred` 轮询；重启后 MUST 重新轮询或按重试上限取消。取消 MUST 尽力调用 `cancelDeferred`，失败 MUST 记录而不抛出未捕获异常。

#### Scenario: Deferred survives restart

- **WHEN** 收到 deferred 响应后进程被杀
- **THEN** 重新打开后按原 handle 与 `pollAt` 继续轮询，最终写入 assistant 结果

#### Scenario: Cancelled deferred is not polled forever

- **WHEN** 轮询达到重试上限
- **THEN** 调用 cancelDeferred（若 provider 支持）并结束 run，记录原因

### Requirement: Built-in generation, tool, and compaction tasks

Generation 任务 MUST 从 `pi.agent`/`pi.provider`/transcript 重建请求，复用 `PiAISDK` Provider 与重试/溢出分类；流式进度 MAY 以 deferred 提交写入 `pi.live`；turn 边界与工具轮次 MUST 与 `PiAgentCore` 一致。Tool 任务 MUST 校验参数、执行工具、持久化结果与 usage。Compaction 任务 MUST 生成 `CompactionEntry`，包含 `summary`、`firstKeptEntryId`、`tokensBefore`、`usage`、`details`（`readFiles`/`modifiedFiles`）与 `fromHook=false`；hook 提供的结果 MUST 写 `fromHook=true` 并保留其 `details`。

#### Scenario: Compaction checkpoint is durable

- **WHEN** 压缩在生成摘要后被重启
- **THEN** 已完成摘要作为检查点复用，不重复调用模型

#### Scenario: Usage is recorded

- **WHEN** generation 或 compaction 成功
- **THEN** 对应 entry 或文档包含 provider 报告的 usage 与成本

### Requirement: Durable CLI and read-only open

`PiKit` MUST 提供 `--durable-store <path>` 启用 durable 运行，`--durable-read-only` 以只读方式打开；只读打开 MUST NOT 恢复工作或写入，任何会运行任务的调用 MUST 报错。启用 durable 时，`print`/`rpc`/`repl` MUST 在打开时自动恢复未完成工作，并在关闭时停止而不写终态。

#### Scenario: Read-only store rejects work

- **WHEN** 以 `--durable-store x --durable-read-only` 提交输入
- **THEN** 命令失败并说明 store 为只读

#### Scenario: Restart via CLI continues run

- **WHEN** 上次 `pikit --durable-store x -p ...` 被 `kill -9`
- **THEN** 再次运行同一命令后，未完成 submission 继续并输出结果或明确失败
