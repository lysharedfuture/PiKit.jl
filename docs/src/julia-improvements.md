# Julia 改进建议记录

> 规范：`specs/development-process/spec.md`。本文记录一期 W1–W5、二期 2A–2D、三期 3A–3E 的实际观察、上游约束与 Julia 替代方案。
> 每波至少 3 条；必选 ID 与主题以规范中的 Required topics 表为准。
> 发现上游差异时先写 `上游`/`观察`，在该 wave 结束前补齐 `Julia 方案`/`结论`；不要留到该期发布前补写。

## 记录格式

```markdown
### <wave-id>-<nn> <主题>
- 上游：<path>:<line>
- 观察：TypeScript 做法与约束。
- Julia 方案：Julia 替代与原因。
- 结论：采纳 | 建议上游 | Julia 生态缺口
```

字段规则：

- `上游`：`.upstream` 下的 `<path>:<line>`。
- `观察`：TypeScript 做法与约束，写事实，不写评价。
- `Julia 方案`：本实现采用的替代与原因。
- `结论`：`采纳` / `建议上游` / `Julia 生态缺口`。

## W1 AI 层

### W1-01 异步流：AsyncIterator vs Channel/Task

- 上游：packages/ai/src/types.ts:1
- 观察：Provider 以 `AsyncIterable<AssistantMessageEvent>` 暴露流，消费方 `for await` 逐事件处理；事件对象携带共享的 `partial` 消息引用。
- Julia 方案：`AssistantMessageEventStream` 包装 `Channel(32)` 与生产者 `Task`，用背压保持内存线性；`Base.iterate` 委托 channel，`result` 等待 task；`partial` 明确为共享实时对象，需要快照的消费方自行复制。
- 结论：采纳

### W1-02 SSE 客户端解析

- 上游：packages/ai/src/api/openai-completions.ts:1
- 观察：OpenAI/Anthropic 适配器都手写逐行 SSE 解析：去 CR、`data:` 多行拼接、注释忽略、空行 dispatch、EOF flush。
- Julia 方案：`foreach_sse(f, io; signal)` 用 `readline` 逐行解析并在每行前轮询 `AbortToken`；中途中止时关闭 body 解除阻塞，返回而不抛异常。
- 结论：采纳

### W1-03 JSON Schema 校验错误路径

- 上游：packages/ai/src/utils/validation.ts:1
- 观察：工具参数校验失败时错误消息包含工具名、JSON 路径与原因；`argumentsError` 短路 schema 校验并直接作为失败信息。
- Julia 方案：`validate_arguments(name, schema, args)` 递归实现关键字子集并在路径中使用 `$`、`.prop`、`[i]`；`ToolCall.arguments_error` 非空时由 AgentCore 直接生成失败结果。
- 结论：采纳

## W2 AgentCore

### W2-01 AbortSignal vs `AbortToken` + IO close

- 上游：packages/agent/src/agent-loop.ts:1
- 观察：AgentCore 通过 DOM `AbortSignal` 传播取消，HTTP body、工具进程与重试 sleep 分别监听 abort 事件。
- Julia 方案：`AbortToken` 提供 `abort!`/`on_abort`/`is_aborted`，阻塞点轮询；HTTP body 与子进程在 abort 回调中关闭/杀进程树；`on_abort` 在锁外执行回调避免重入。
- 结论：Julia 生态缺口

### W2-02 `Promise.all` 并发与事件顺序

- 上游：packages/agent/src/agent-loop.ts:1
- 观察：工具批次默认并行，`tool_execution_end` 按完成顺序发出，而 `toolResult` 消息按 assistant 源顺序写入 transcript。
- Julia 方案：`@async` 执行并在完成时发结束事件，收集结果后按源顺序生成 `ToolResultMessage`；所有 emit 经 `ReentrantLock` 串行化。
- 结论：采纳

### W2-03 结构化消息 union vs 抽象类型

- 上游：packages/ai/src/types.ts:1
- 观察：TypeScript 用 discriminated union 表示 `System|User|Assistant|ToolResult|Custom` 消息，CodingAgent 自定义消息也参与同一 union。
- Julia 方案：以 `AbstractMessage` 为根，四个 LLM 消息与 `BashExecutionMessage`/`CompactionSummaryMessage` 子类型继承；`coding_convert_to_llm` 显式转换/丢弃未知类型。
- 结论：采纳

## W3 CodingAgent 工具

### W3-01 进程组超时/杀树

- 上游：packages/coding-agent/src/utils/shell.ts:1
- 观察：bash 以 detached 进程组启动，超时或中止时 `SIGKILL` 整个进程组；macOS 先 `SIGSTOP`，Windows 使用 `taskkill /F /T`。
- Julia 方案：`detach(cmd)` 创建独立会话，`ccall(:kill, -pid)` 杀组并回退到单进程；Windows 调 `System32\taskkill.exe`；超时/中止后等待进程回收。
- 结论：采纳

### W3-02 rg/fd 外部工具管理与 `.gitignore` 语义

- 上游：packages/coding-agent/src/utils/tools-manager.ts:1
- 观察：grep/find 复用 ripgrep/fd 的 `.gitignore`、隐藏文件与二进制跳过语义；上游通过外部工具路径解析，且新包不应在运行时下载第三方二进制。
- Julia 方案：`grep` 使用 `ripgrep_jll.rg()`、`find` 使用 `fd_jll.fd_executable()`，全平台二进制由 Pkg/Artifacts 提供；拆分时临时 `ensure_tool` 下载路径在 `fd_jll` 注册后删除，`--offline`/`PIKIT_OFFLINE` 随之退役（`fd_jll 10.3.0+0`）。
- 结论：采纳

### W3-03 文本 diff 实现

- 上游：packages/coding-agent/src/core/tools/edit-diff.ts:1
- 观察：edit 返回结构化 `diff` 与 unified `patch`，按行显示增删。
- Julia 方案：`_line_diff` 使用 LCS 动态规划生成行级 diff，`_unified_patch` 加 `---/+++` 头；仅用于展示，不参与写回。
- 结论：采纳

### W3-04 子进程环境继承与 `PI_*` 覆盖

- 上游：packages/coding-agent/src/utils/shell.ts:1
- 观察：`getShellEnv` 复制父进程环境，仅覆盖 `PATH` 前缀与 `PI_*` 会话变量，不剥离 `*_API_KEY`/`*_TOKEN`。
- Julia 方案：`get_shell_env` 复制 `ENV`，删除并重设五个 `PI_*` 键，`PATH` 前置 `PIKIT_AGENT_DIR/bin`；安全边界明确为 OS 用户权限。
- 结论：采纳

### W3-05 login shell 取舍

- 上游：packages/coding-agent/src/utils/shell.ts:1
- 观察：默认使用非 login shell，避免 `.bashrc`/`.profile` 的输出与别名污染工具执行；Windows 优先 Git Bash。
- Julia 方案：`get_shell_config` 对齐上游解析顺序（自定义 shellPath → Git Bash → `/bin/bash` → PATH bash → sh），不提供 login shell 开关。
- 结论：采纳

## W4 CLI 与模式

### W4-01 CLI 解析与 `@file`/`--`

- 上游：packages/coding-agent/src/cli/args.ts:1
- 观察：CLI 支持 `--` 终止选项、`@file` 注入 prompt/图片、可重复选项与工具增删表达式。
- Julia 方案：`parse_cli` 手写解析器，保持短/长选项、`--`、`@file`、`--tools +/-` 与退出码语义；图片扩展名读取为 base64。
- 结论：采纳

### W4-02 REPL 的 Ctrl+C 中止

- 上游：packages/coding-agent/src/cli/args.ts:1
- 观察：REPL 运行中 Ctrl+C 触发 abort，随后仍可继续输入下一条消息。
- Julia 方案：prompt 在独立 `Task` 中运行，主任务捕获 `InterruptException` 后 `abort!` 并等待任务结束；REPL 循环继续。
- 结论：采纳

### W4-03 无差分渲染 TUI 的取舍

- 上游：packages/coding-agent/src/cli/args.ts:1
- 观察：上游交互式 TUI 使用全屏差分渲染、组件树与主题系统。
- Julia 方案：一期只做行式 REPL，流式输出 text/thinking 与工具状态；全屏 TUI 与主题留到二期，避免引入终端渲染依赖。
- 结论：Julia 生态缺口

## W5 会话、压缩与发布

### W5-01 会话树/压缩 token 估算

- 上游：packages/coding-agent/src/core/compaction/compaction.ts:1
- 观察：上游以 chars/4 估算消息 token，优先使用最后一条有效 assistant 的 usage 作为锚点，只估算其后的尾部消息。
- Julia 方案：`estimate_tokens` 按消息类型计 chars/4，image 固定 4800 字符；`estimate_context_tokens` 锚定最后 usage 并只估算尾部；压缩切点回退到 user 轮次起点。
- 结论：采纳

### W5-02 v3 兼容读取的未知 entry 策略

- 上游：packages/coding-agent/src/core/session-manager.ts:1
- 观察：v3 会话允许扩展自定义 entry；读取方必须保留未知 entry 的 `id`/`parentId`/`timestamp` 才能维持树链。
- Julia 方案：未知类型解析为 `UnknownEntry` 并保留原始 JSON，不写回；已知 entry 的未识别键进入 `extra`，`to_json` 先复制 `extra` 再覆盖已知字段。
- 结论：采纳

### W5-03 补充主题：失败 assistant 不写会话

- 上游：packages/coding-agent/src/core/session-manager.ts:1
- 观察：上游保留失败 assistant 消息，并用 `context_edit{replacement:null}` 从模型上下文排除；读取侧兼容该排除语义。
- Julia 方案：一期 `message_end` 只持久化 user/toolResult/bashExecution 与成功 assistant；读取上游会话时应用 `context_edit` 的 null 排除（含其 toolResult），替换语义留到二期。
- 结论：建议上游

## 二期（v0.2–v0.4）

2A–2D 主题已在 `specs/development-process/spec.md` 登记；各条目在该 wave 收口前补齐四字段，未收口的条目只有标题。

## 2A 包边界与依赖方向

### 2A-01 包边界与依赖方向

- 上游：packages/coding-agent/package.json:44
- 观察：上游按 npm 包分层发版：`pi-coding-agent` 依赖 `pi-agent-core` 与 `pi-ai`，`pi-agent-core` 只依赖 `pi-ai`（`packages/agent/package.json:26`）；依赖方向单向，由包管理器强制。
- Julia 方案：单体仓库拆为四个包（`PiAISDK ← PiAgentCore ← PiCodingAgent ← PiKit`），依赖写入各自 `Project.toml` 的 `[deps]`/`[compat]`，开发期用相对 `[sources]` 解析；`scripts/check-package-boundaries.jl` 静态校验 `using`/`import`/`include`/限定名，禁止反向依赖与跨包 `include`。
- 结论：采纳

### 2A-02 类型身份与模块别名

- 上游：packages/ai/src/index.ts:1
- 观察：每个上游包只有一个模块实例，类型身份由包入口唯一决定；`pi-ai` 入口保持 side-effect free，provider 工厂与注册放在子路径导出，避免根导入触发全局注册。
- Julia 方案：子包源码只以包名限定引用（`PiAISDK.*`），不复制模块；`PiKit` 用 `const AI = PiAISDK` 等别名保持一期路径，`PiKit.AI === PiAISDK` 保证类型身份唯一；provider 注册只在 `PiAISDK.__init__`，`PiKit.__init__` 不再重复调用，避免 `PROVIDER_MODELS` 出现重复项。
- 结论：采纳

### 2A-03 日志安装点与库设计

- 上游：packages/coding-agent/src/core/crash-log.ts:1
- 观察：上游把日志落盘放在应用层：`coding-agent` 的 `core/crash-log.ts` 读取 agent dir 并写文件，可复用库不接管全局输出。
- Julia 方案：子包只使用 stdlib `Logging` 的宏与 `_group=LOG_TAG`；文件 sink（`TagFilterLogger`/`install_logging!`）只在 `PiKit.__init__` 安装一次；单独 `using PiAISDK` 保留调用方 logger，测试用 `with_logger` 或子进程断言未创建日志文件。
- 结论：采纳

## 2B 持久运行时

### 2B-01 持久存储格式与单写者

- 上游：packages/durable/docs/spec.md:1
- 观察：上游 JSONL format 1 用 `main.jsonl` commit marker 加 task/doc sidecar；只有 marker 落盘后的状态可见，末尾残行可截断，完整坏行必须拒绝打开；单写者。
- Julia 方案：`PiDurable.JsonlStorage` 实现 marker/sidecar、`fsync` 选项、末尾残行截断、完整行校验与 `StoreLockedError`/`StoreCorruptError`；打开时扫描 record 推导 max id/seq；`MemoryStorage` 共用行为。锁为 `.lock` 目录 + PID 探测，崩溃残留可强制清理。格式子集已落地；上游真实 fixture 互操作仍需手工验证。
- 结论：采纳

### 2B-02 effect 三明治与 replay 策略

- 上游：packages/durable/docs/spec.md:1
- 观察：外部 effect 必须在事务外执行，顺序为“提交意图 → 执行 → 提交结果”；`replay=never` 在结果未知时不得重跑，`safe` 可复用已提交结果或重跑。
- Julia 方案：`PiAgentCore.Tool` 新增 `replay`/`output_schema`；`PiDurable` 工具任务先持久化 intent，再执行，最后提交 result；`:never` 遇到 intent 无 result 直接失败为“outcome unknown”，`:safe` 复用 checkpoint 或重跑；`output_schema` 不进入 provider declaration。
- 结论：采纳

### 2B-03 deferred 轮询与崩溃恢复

- 上游：packages/ai/src/types.ts:1
- 观察：deferred 响应携带 provider 侧 handle，durable 任务持久化 handle 与下次轮询时间，重启后按 provider 能力继续或取消；崩溃注入用可重复的进程退出点验证恢复。
- Julia 方案：`PiAISDK` 增加 `DeferredHandle`/`AssistantMessage.deferred` 与 provider `fetch_deferred`/`cancel_deferred` 能力位；`PiDurable` generation 任务持久化 `deferred`/`pollAt`，重启后轮询，达到上限调用 cancel；`PIKIT_DURABLE_CRASH_POINT` 覆盖 marker/sidecar/tool/deferred 阶段，子进程验证“marker 前崩溃不可见”。当前 generation 停在 handler 级，尚未接入完整 agent turn。
- 结论：采纳

### 2B-04 文档事务子集与 chord 替代

- 上游：packages/durable/src/documents.ts:1
- 观察：上游文档由 chord 提供定义、版本、草稿、读后写与观察；完整移植会引入对象运行时与 codemode 等超范围能力。
- Julia 方案：`PiDurable.Documents` 提供 `DocumentDef`、`DocTransaction`、版本检查、事务内读后写、回滚与整值提交；提供 `pi.agent`/`pi.provider`/`pi.live`/`pi.inbox`/`pi.usage` 内置文档。不移植 chord，不支持的上游 delta 语义以整值或报错处理。
- 结论：采纳

## 2C AI Provider 扩展

### 2C-01 HTTP/SSE 手写 vs 厂商 SDK

- 上游：packages/ai/src/api/openai-responses.ts:1
- 观察：上游每个 API 模块直接拼请求并解析 SSE/流式帧，不引入厂商 SDK；provider 差异集中在请求翻译与事件映射，便于快照测试。
- Julia 方案：`PiAISDK` 用 `HTTP.jl` + 自写 SSE/事件循环实现全部 2C provider；`PROVIDERS` 只按 api 分派，ProviderSpec 承载 endpoint/env/auth，测试用本地 mock 与请求/事件快照，不依赖厂商 SDK。
- 结论：采纳

### 2C-02 OAuth 与凭据存储

- 上游：packages/ai/src/auth/oauth/anthropic.ts:15
- 观察：上游以 Authorization Code + PKCE、loopback 回调与粘贴回退完成登录；凭据写入 auth.json，token 只经 Authorization 头使用，错误日志不包含 token。
- Julia 方案：`PiAISDK/src/auth/oauth.jl` 实现 PKCE(S256)、state 校验、Anthropic/OpenAI ChatGPT 端点与 loopback/粘贴；`store.jl` 以 `$PIKIT_AGENT_DIR/auth.json` 为规范写入（0600），按 provider 跨进程文件锁做 read-modify-write，过期 token 在锁内单次刷新并持久化；`pikit auth login/status/logout` 只输出 provider、类型与过期信息。
- 结论：采纳

### 2C-03 长缓存与 provider 能力矩阵

- 上游：packages/ai/src/api/anthropic-messages.ts:1
- 观察：上游把缓存能力放在 provider/model compat：Anthropic 用 cache_control，OpenAI 用 prompt_cache_key/retention，Bedrock 用 cachePoint；不支持时静默省略而不是报错。
- Julia 方案：`cache_retention`（`:none`/`:short`/`:long`）与 `session_id` 由各适配器映射到 provider 字段；`supportsCache`/`supportsLongCacheRetention` 等 compat 控制是否发送，`docs/src/cli.md` 记录矩阵；测试断言 long-cache 请求体含预期字段、非支持 provider 不含。
- 结论：采纳

### 2C-04 AWS SigV4 与二进制 event-stream

- 上游：packages/ai/src/api/bedrock-converse-stream.ts:1
- 观察：上游手写 SigV4 规范化/签名，并用二进制 event-stream 帧（prelude、headers、CRC32）解析 Bedrock ConverseStream；错误帧与 CRC 失败必须终止。
- Julia 方案：`SHA` 标准库实现 SigV4（含 session token 与 AWS 官方签名向量测试）；自写 CRC32/帧解析与 `contentBlockStart/Delta/Stop`、`messageStop`、`metadata` 映射，CRC/长度错误或异常帧生成 error 事件并停止消费；缓存点按 compat 注入。
- 结论：采纳

## 2D Schema、MCP 与遥测

### 2D-01 JSON Schema 编译与 unevaluated 语义

- 上游：packages/schema/src/compiler.ts:1
- 观察：上游把 draft 2020-12/7 schema 编译成闭包，支持 `$ref`/`$dynamicRef`、`unevaluatedProperties`/`unevaluatedItems`、formats 与 coerce，且不使用 `eval`；官方 suite 通过 2,222/2,223 core 测试。
- Julia 方案：`PiSchema` 零依赖编译为校验器闭包，覆盖 draft 选择、`$id`/`$anchor`/动态引用、`unevaluated*`、formats 与 `coerce`/`parse`；vendor 官方 JSON-Schema-Test-Suite 并按精确 `KNOWN_FAILURES` 白名单门禁（名单外零失败，名单内必须失败）。当前已知差异集中在 IDNA/IRI/URI/ECMA 正则，报告逐条列出。
- 结论：采纳

### 2D-02 ECMA 正则兼容

- 上游：packages/schema/src/formats/index.ts:1
- 观察：上游 formats 依赖 JavaScript 正则语义；Julia `Regex` 使用 PCRE2，字符类、Unicode 属性与回溯行为不保证一致。
- Julia 方案：`PiSchema` 不静默降级：不支持或无法安全翻译的 pattern/format 直接报错；format 与 pattern 差异单独统计并列入 `KNOWN_FAILURES`，避免用“通过率”掩盖语义差异。
- 结论：Julia 生态缺口

### 2D-03 MCP 传输与工具桥接

- 上游：packages/mcp/src/transports/stdio.ts:1
- 观察：上游手写 JSON-RPC 关联、stdio 换行 framing、Streamable HTTP 的 session/GET 流与 Pipe；工具以 `mcp__server__tool` 命名并规整输入 schema，失败以 `isError` 结果返回。
- Julia 方案：`PiMCP` 用 `JSON`/`HTTP`/`Sockets` 实现同一套传输与客户端；stdio 关闭按 stdin→SIGTERM→SIGKILL 升级；`PiCodingAgent` 读取 `mcpServers`，按 server 禁用失败、注册工具与 resources 工具，无配置时不启动进程。
- 结论：采纳

### 2D-04 遥测显式上下文与脱敏

- 上游：packages/telemetry/src/index.ts:1
- 观察：上游 telemetry 是显式 context 契约，无 exporter、无全局 current-span；NOOP 与内存实现并存；属性只放 ID/计数/状态，`render_trace` 只渲染传入 span。
- Julia 方案：`PiTelemetry` 零依赖实现 context/span、NOOP、内存 store、metrics、propagation 与森林 render；`PiAISDK` 通过 `StreamOptions.telemetry` 接入 `pi.ai.request`/`pi.ai.poll`，不记录 prompt/结果/凭据，`PIKIT_TELEMETRY=off` 零记录。
- 结论：采纳

### 2D-05 Skills 发现、来源与 prompt 注入

- 上游：packages/coding-agent/src/core/skills.ts:1
- 观察：上游按 `SKILL.md` frontmatter、ignore 规则与来源合并发现 skills，以 `<available_skills>` 注入 prompt，并支持 `/skill:name` 显式调用；同名冲突产生诊断而非静默覆盖。
- Julia 方案：`PiCodingAgent` 实现相同发现/校验/冲突/调用语义，来源扩展为 `.pi`、agentDir、`.agents`、`--skill`、settings 与 package；`.gitignore`/`.git/info/exclude` 交给 `GitIgnore.jl`，`.ignore`/`.fdignore` 用同一 matcher 的内存规则适配；`--no-skills` 关闭自动发现。
- 结论：采纳

### 2D-06 MCP 完整客户端：OAuth、resources、prompts

- 上游：packages/mcp/src/oauth/flow.ts:1
- 观察：上游 client 实现 RFC 9728/8414 discovery、DCR/CIMD、PKCE、loopback、refresh 与 401 重试一次，并暴露 resources；prompts `list/get` 缺失。
- Julia 方案：`PiMCP` 定义 storage/auth-provider 注入点，不依赖 `PiAISDK`；实现 discovery、DCR、PKCE、token refresh/401 重试与 loopback 回调；`PiCodingAgent` 把凭据写入 agent store、注册三个只读 resources 工具，并把 prompts 映射为 `/mcp:prompt`，不注册为 Tool。
- 结论：采纳

## 2E 上游 1.6.1 同步与 0.3.0

### 2E-01 上游 1.6.1 strict/retry/provider 行为同步

- 上游：packages/ai/src/providers/compat-schema.ts:1
- 观察：1.6.1 将 strict mode、错误重试、SSE 线性解析和 provider 默认模型集中在 compat/适配器；静默降级会把不支持的 strict 请求伪装为成功。
- Julia 方案：`PiAISDK` 按 compat 发送 Google `VALIDATED`、Anthropic/Bedrock strict 与 Claude 超限回退；SSE 只扫描新增 chunk；`pi-decision` 使用 `/decision` 协议；Node bundle/session-resource 特性在兼容矩阵明确列出。
- 结论：采纳

### 2E-02 MCP result/model content helper 与传输修复

- 上游：packages/mcp/src/result-schema.ts:1
- 观察：1.6.1 把 MCP 工具的输出 schema、嵌入资源、二进制保存和 resource link 提示下沉到 `pi-mcp`，避免 coding agent 重复实现。
- Julia 方案：`PiMCP` 新增 `create_mcp_result_schema`、`to_mcp_model_content` 和 `mcp_server_summary`；`PiCodingAgent` 只负责保存路径与 20KB 限制，不再维护第二套内容转换。
- 结论：采纳

### 2E-03 coding 工具路径、输出与会话兼容

- 上游：packages/coding-agent/src/core/tools/find.ts:1
- 观察：1.6.1 明确 find/grep 的相对路径语义，修复 bash 全文输出保存失败、edit 行尾、read 图片提示和 notices 设置。
- Julia 方案：`PiCodingAgent` 让 find 以搜索目录为 cwd、grep 保留 ripgrep context 行；bash 增加 `full_output_error`；edit 先算 diff 再写；read 用 `imageUnsupportedByModel` details；notices 迁移到 `notices.*`。
- 结论：采纳

### 2E-04 durable 1.6.1 core subset 边界

- 上游：packages/durable/src/signals.ts:1
- 观察：1.6.1 durable 引入 signals、parks/gates、tagged breaking shapes、ConversationTranscript/window/watch 和 StoreStorage；当前 PiDurable 只有 JSONL/task core。
- Julia 方案：`PiDurable 0.3.0` 明确发布为 `1.6.1 core subset`，保留 JSONL、原子提交、documents、task replay、deferred polling、read-only 与 crash recovery；其余能力不提供 stub，列入兼容矩阵排除项。
- 结论：采纳

## 三期（v0.5–v1.0）

未开始。3A–3E 启动前须在 `specs/development-process/spec.md` 登记必选主题与 ID，再按同一格式记录，每波至少 3 条。
