# RULES — PiKit 开发纪律

> 本文件约束 PiKit 的开发纪律。各一级章节相互独立；目前包括任务分级与 spec-superflow、GitHub 提交与发布、发布 tag（根包与子包）、包依赖与上游一致、注册前置检查、本地注册表、文档、日志，后续新增纪律追加同级章节。

## 任务分级与 spec-superflow

- 每个任务开始前 MUST 先分级为“简单”或“一般及以上”，并记录一句依据。
- 仅当同时满足以下全部条件时，MAY 直接处理：
  1. 变更不超过 3 个文件、200 行（不含生成文件与 Manifest/lock）；
  2. 不改变公开 API/导出、包边界、依赖、版本/compat、配置或 CLI 语义、数据/协议/会话格式；
  3. 不涉及认证/凭据/安全、持久化/迁移、并发/生命周期、外部副作用；
  4. 根因与改法唯一，不需要方案比较或架构决策；
  5. 现有测试或单条本地命令即可验证，无需新增/修改行为测试；
  6. 不涉及发布、tag、Release、General 注册、CI 或分支保护。
- 任一条件不满足，或无法确定，MUST 归为“一般及以上”。
- “一般及以上” MUST 在第一次修改代码或规范性文档前进入 spec-superflow：新建 change 用 `workflow-start`，已有 change 用 `resume`。MUST NOT 先实现、后补 workflow。
- “一般及以上”中，需求明确且有界 MAY 走 `direct`；行为不确定、跨包、架构或协议兼容有争议 MUST 走 `planned`。
- 分级不因改动行数少而豁免语义风险：1 行的认证、版本、协议或 schema 改动仍属于“一般及以上”。
- 执行中发现超出简单边界，MUST 停止直接处理，转入 spec-superflow；已完成部分记录到新 change 或现有 change，不得静默继续。
- 简单任务 MUST 在回复或提交说明中记录 `分级：简单；理由：...`；一般及以上以 change/state 为记录，不另建台账。

### 简单任务判定

简单任务 MUST 同时满足上节全部六个条件：

| 维度 | 简单任务 |
|---|---|
| 规模 | ≤3 个文件，≤200 行；不含生成文件与 Manifest/lock |
| 影响面 | 无公开 API、包边界、依赖、版本/compat、CLI/config、schema/协议/会话格式变化 |
| 风险 | 无认证/凭据/安全、无持久化/迁移、无并发/生命周期、无外部副作用 |
| 不确定性 | 根因和改法唯一，无需方案比较 |
| 验证 | 现有测试或一条本地命令即可证明；无需新增行为测试 |
| 交付 | 不涉及发布、tag、Release、注册、CI、分支 |

### 示例

- 可直接处理：单文件文档错别字/坏链接/格式修正；日志或错误文案、注释、单行格式化；根因明确且现有测试能覆盖的单文件小 bug；单个非规范性 README 示例修正。
- 必须走 spec-superflow：新功能、新 Provider、新包、新工具；行为变更或需要新增回归测试的 bug；公开 API/导出符号/schema/协议/会话或 durable 格式/CLI 语义；依赖、版本、compat、包边界、TagBot/CI/发布/注册；认证、凭据、安全、持久化、迁移、并发、外部副作用；跨 3 个文件以上或超过 200 行；根因不明、需要选型/架构讨论、跨包协作；修改 RULES、specs、design、tasks、ROADMAP 等规范性/流程文档；自动格式化/批量重命名等跨多文件变更。

### 边界

- 纯测试补充：≤3 文件、不改生产代码、无新依赖/测试基础设施时 MAY 视为简单；需要新测试框架、fixture 机制或跨包测试时属于“一般及以上”。
- 文档-only：单文件 typo/link 属于简单；新增或改变规范、契约、路线图、发布材料属于“一般及以上”。
- 版本 bump：即使只改几行，因涉及全包版本/compat/注册，属于“一般及以上”。
- 不确定时 MUST 默认升级：宁可多走一次 `direct`，不得用“看起来很小”绕过 workflow。

## GitHub 提交与发布

- 向 GitHub 推送代码、创建/更新 PR、创建 tag、创建 Release、触发 General 注册或文档部署前，MUST 先获得用户明确确认。
- 本地 `git commit`、构建、测试和文档本地构建不需要确认。
- 确认必须明确目标：仓库、分支、commit、版本号；不得以历史对话中的“继续”视为永久授权。
- 未经确认，禁止执行 `git push`、`gh pr create`、`gh pr edit`、`gh release create`、`gh release edit`、tag 推送或 Registrator 触发评论。
- 推送失败或部分成功时，MUST 报告实际远端状态，不得静默重试或改变目标。
- tag 与 Release 仍须遵守下一节的 TagBot 规则。

## 发布 tag（根包与子包）

### 通用

- 所有发布 tag（根包 `vX.Y.Z` 与子包 `<Package>-vX.Y.Z`）MUST 由 TagBot 创建。
- 禁止手工 `git tag`、`gh release create` 或推送 release tag。
- 注册合并后等待 `JuliaTagBot` 创建 tag 与 Release；TagBot workflow 见 `.github/workflows/TagBot.yml`。
- 重新发布已注册版本前，先删除旧 tag/Release，再在最终 commit 上重新触发 `@JuliaRegistrator register`，让 TagBot 按 registry tree 重建 tag。
- TagBot workflow MUST 为每个包提供一个独立 step；缺少 step 视为发布配置未完成。

### 根包

- 根包 `PiKit` 的 tag 形如 `vX.Y.Z`，由不带 `subdir` 的 TagBot step 创建。

### 子包

- 每个子包 MUST 有独立的 TagBot step 并设置 `subdir`（`PiAISDK`、`PiAgentCore`、`PiCodingAgent`）。
- 子包 tag 形如 `<Package>-vX.Y.Z`；根包 tag 与子包 tag 互不替代。
- 新增子包时 MUST 同时新增其 TagBot step 与 `docs/make.jl` 条目。

### Release notes

- 每次调用 Registrator 时，`@JuliaRegistrator register` 评论 MUST 在同一评论内包含 `Release notes:` 段落。
- 格式：

  ```text
  @JuliaRegistrator register

  Release notes:

  ## Changes
  - ...
  ```

- 新版本 MUST 写用户可见变化；破坏性变更 MUST 单独列出并说明影响。
- `0.x` 的 minor 版本提升（例如 `0.2.0 → 0.3.0`）MUST 按 breaking change 写 release notes，包含 `Breaking changes`、`breaking` 或 `changelog` 段落；即使没有公开 API 破坏，也 MUST 写明“No public API breaking changes; this is the stack version bump. See the changelog.”，不得省略。
- 首次发布写 `Initial release ...`；后续版本按 `Added / Changed / Fixed / Breaking` 组织。
- Release notes MUST 与触发评论在同一条消息内，不得另发评论后补；否则 Registrator 不会关联。
- 子包触发行 MUST 带 `subdir=<dir>`，notes 格式与根包一致。
- 修改 notes 后重新触发同一版本，注册 PR 会更新。
- TagBot 会把同一段 notes 写入 GitHub Release。

## 包依赖与上游一致

- 仓库 MUST 在 `specs/package-boundaries/dependencies.toml` 维护唯一的包依赖图：包集合、UUID、内部 `deps`/`weakdeps`、`order`（拓扑序与注册顺序）、上游映射与版本基线。
- 每个包的内部依赖 MUST 与该图一致；`Project.toml` 的 `[deps]`/`[weakdeps]`、`[compat]`、`[sources]`、`[extensions]` MUST 同步。内部依赖缺 `[compat]`、weakdep 缺 extension、`[sources]` 指向非依赖或不存在的路径，均视为违规。
- 依赖方向 MUST 只从 `order` 中较后的包指向较前的包；任何包 MUST NOT 依赖 `PiKit`；`PiSchema`、`PiTelemetry` MUST 零依赖；`PiMCP` MUST NOT 依赖 `PiAISDK` 及以上。禁止循环依赖与跨层边。
- 内部依赖边 MUST 与上游 `packages/*/package.json` 的同向映射一致。任何增加、省略或强弱变化 MUST 在图中 `[[deviations]]` 登记 `kind`（`added`/`omitted`/`weak`）、`reason` 与 `change`；`change` MUST 指向存在的 change。只比较已移植或 `planned` 的上游包；未移植包（`chord`/`codemode`/`env`/`tui`）不参与。
- 登记为 `added` 的偏差 MUST 在 `revisit` 写明清偿时点；时点到达后 MUST 改为上游结构并删除偏差，MUST NOT 让偏差成为永久豁免。
- 暂未落地的包或边 MUST 写入 `planned`/`[[planned_edges]]` 并带 `change`；落地时 MUST 在同一 PR 提升为 `packages`/manifest。`--strict` 下仍有 planned 即失败，`change` 收口前 MUST 清零。
- 第三方依赖 MUST NOT 为对齐上游而镜像；其 `[compat]` 仍由 `scripts/check-project-rules.jl` 检查。
- 新增包、增删依赖、调整 `[weakdeps]`、变更上游基线或升级 `.upstream` 后 MUST 在同一 PR 更新依赖图；提交前 MUST 运行 `scripts/check-package-dependencies.jl --no-upstream` 与其 `--self-test`，CI 失败不得合并。
- `.upstream` 可用时 MUST 运行 `scripts/check-package-dependencies.jl --upstream .upstream`；`upstream_version` 与上游 `package.json` 不一致即失败。release 前与上游升级后 MUST 运行一次。

## 注册前置检查

- 包名 MUST 至少 5 个 ASCII 字符，MUST NOT 以 `jl` 结尾、以 `Ju` 开头或包含 `julia`。
- 包代码顶层目录（子包即子包目录）MUST 有 OSI 认可的 `LICENSE`。
- `Project.toml` MUST 包含 `name`/`uuid`/`version`；`[compat]` MUST 为所有依赖与 `julia` 提供上界，且 `julia` 上界只覆盖有限个 breaking release。
- 名称相似度 MUST 在提交注册前用 AutoMerge 官方 `meets_distance_check` 对当时 General 全量包名验证。
- 判定相似时 MUST 先评估改名；若因与上游包名对齐而保留（例如 `PiMCP` 与已注册 `PiMPC` 距离 1），MUST 在 General PR 中写明理由、请求 maintainer 施加 `Override AutoMerge: name similarity is okay` 或人工合并，并在 ROADMAP/变更文档记录该决定。
- `Override AutoMerge: name similarity is okay` MUST NOT 用于掩盖名称长度、`LICENSE`、文档或 compat 问题；这些门禁仍须独立满足。
- 注册顺序 MUST 与 `specs/package-boundaries/dependencies.toml` 的 `order` 一致；每条 Registrator 评论 MUST 内嵌 release notes（见“发布 tag / Release notes”）。
- 版本策略：破坏性变更升 minor（`0.x` 内即为 minor），否则 patch；版本一致性见下方“包版本一致性”。已注册版本 MUST NOT 重复使用。
- 提交注册前 MUST 运行 `scripts/check-project-rules.jl` 与 `scripts/check-package-dependencies.jl --no-upstream`，任一失败不得触发 Registrator。

### General AutoMerge 反馈处理

- 注册 PR 出现 `AutoMerge Guidelines which are not met` 时，MUST 先按 bot 指出的具体 guideline 修复；MUST NOT 通过关闭并重开 PR、手工合并、修改版本号或删除包元数据绕过该门禁。
- `0.x` 的 minor bump 默认视为 breaking。修复 release notes 后，MUST 在同一个注册 issue 重新提交 `@JuliaRegistrator register subdir=<package>`，保持版本、subdir 和 tree 不变；Registrator 会更新现有 General PR，MUST NOT 为同一版本创建第二个注册 PR。
- `[noblock]`、`Override AutoMerge` 和人工合并 MUST NOT 用于绕过 release notes、semver、compat、`LICENSE`、文档、测试或包名长度问题；名称相似度是唯一常规 override，且只能在其他门禁独立满足后使用。
- AutoMerge 未通过时 MUST NOT 触发下一波依赖包的注册；当前 PR 的失败规则、重触发时间、Registrator 更新结果和最终状态 MUST 记录到 release materials 或对应 issue。
- 修复后 MUST 等待新的 AutoMerge 结果；旧评论和旧检查结果不是当前证据。只有新的 AutoMerge 通过或明确记录的人工合并才计为注册完成。

## 包版本一致性

- 本仓库所有发布或待发布的 Julia 包 MUST 使用同一个 `version`，并与根包 `PiKit` 一致。包集合以 `specs/package-boundaries/dependencies.toml` 的 `packages` 与 `planned` 为准（当前实际为 `PiKit`、`PiAISDK`、`PiAgentCore`、`PiCodingAgent`、`PiDurable`）；未来新增包 MUST 加入同一集合。
- 根 `Project.toml` 的 `[compat]` 对每个子包 MUST 写同一 `major.minor` 范围（例如 `0.2`）；子包对同级依赖的 `[compat]` MUST 使用同一范围。
- 版本 bump MUST 一次性作用于集合内所有包：breaking 变更全部升 minor，其余全部升 patch（`0.x` 内 minor 即 breaking）；MUST NOT 单独 bump 一个包。
- 新包首次加入 MUST 使用当前 stack 版本，MUST NOT 从 `0.1.0` 另起，除非用户在 ROADMAP 或 change 中明确批准例外。
- 已注册版本 MUST NOT 重复使用；注册顺序仍按依赖方向，不由版本号推导。
- 提交注册前 `scripts/check-project-rules.jl` MUST 校验版本与 compat 一致性。

## 本地注册表（LocalRegistry）

术语区分：`LocalRegistry.jl` 是生成/维护 registry 的**工具**；`PiKitRegistry` 是它生成的 **registry 仓库**。二者都不是包依赖——下游“使用”指 Pkg 通过 registry 解析包，而不是在代码里依赖某个包。

- `LocalRegistry.jl` MUST 只安装在全局或共享开发环境，MUST NOT 出现在任何 `Project.toml` 的 `[deps]`/`[extras]`/`[targets]` 中。
- `PiKitRegistry` MUST 由 Pkg 的 registry 机制发现（`Pkg.Registry.add`），MUST NOT 写入任何 `Project.toml`；包间版本约束写在 `[compat]`，`[sources]` 只是本地开发覆盖，二者都不构成对 registry 的依赖。
- General 合并前，MAY 用 `PiKitRegistry` 让下游以 `Pkg.add("PiAISDK")` 等方式解析未注册子包；消费者不需要安装 `LocalRegistry.jl`。
- 登记前包必须是干净的 git 工作区，登记版本 MUST 与将提交 General 的版本一致。
- 本地 registry 的 `repo`/`subdir`/`git-tree-sha1` MUST 与仓库 commit 一致；registry 建立后，提交 General 前 MUST 运行 `scripts/check-registry-parity.jl`。
- 同一包版本 MUST NOT 在多个 registry 中以不同 tree 出现；General 合并后 SHOULD 删除本地对应条目。
- 根包（`PiKit`）的 registry 条目 MUST 指向实际提交 General 的同一 commit；MUST NOT 以不同 tree 提前登记同一版本。
- `LocalRegistry.jl` 的 `register` 默认 `push=false`；推送 registry 仓库前 MUST 按“GitHub 提交与发布”取得确认。
- 使用本地 registry MUST NOT 放宽 General 的任何门禁（名称、许可、文档、compat）。

## 文档（README 与导出 API）

- 每个包目录（含 monorepo 子包）MUST 有 `README.md`，至少包含：包定位、在 `PiAISDK ← PiAgentCore ← PiCodingAgent ← PiKit` 中的位置、上游映射、安装、一个可离线执行的最小示例、文档站链接。
- 每个导出符号 MUST 有 docstring；判定标准为 `Base.Docs.undocumented_names(mod)` 为空。
- `docs/make.jl` MUST 设 `checkdocs = :exports`；每个包 MUST 在 `pages` 中有使用 `@autodocs Modules = [<包>]` 的页面。
- 文档示例 MUST 进入测试（`test/docs_examples.jl` 或等价），使用 `faux` provider 或其它离线路径，MUST NOT 依赖网络。
- 根 `README.md` MUST 顶部有 docs badge 与文档站链接；未发布版本指向 `/dev/`，发布后改为 `/stable/`。
- 修改导出面、示例或文档页时 MUST 同步更新 docstring、`@autodocs` 页面与示例测试；`docs` job 或 `test/docs_audit.jl` 失败即阻断合并。
- 新增包 MUST 同时新增 README、`@autodocs` 页面、`docs/make.jl` 的 `modules`/`pages` 条目与 TagBot step。

## 日志硬纪律

### 文件标识（TAG）

- 每个含日志的 Julia 源文件顶部（模块与 `using` 之后）声明：
  `const LOG_TAG = "<文件名去扩展名>"`。
- 小写 + 下划线；嵌套目录用 `<目录>_<文件>`，例如 `src/coding/tools/read.jl → coding_tools_read`。
- 禁止中文 tag、无 tag、用模块名/函数名/类名代替。
- tag 必须与文件路径唯一对应；重命名文件时同步修改。

### 同步维护

- 代码修改后 MUST 同步修改日志：新增/删除关键路径、状态切换、重试、错误分支时，同步增加、修改或删除对应日志。
- 调整行为、参数、返回语义时，必须同步更新日志级别、消息与结构化字段，不能保留过时日志。
- 重命名/移动源文件时同步更新 `LOG_TAG`。
- 日志变更与代码变更放在同一提交，不得留到后续补写。

### 调用形式

- 统一使用 stdlib `Logging`：
  - `@info "message" _group=LOG_TAG key=value`
  - `@warn "message" _group=LOG_TAG key=value`
  - `@error "message" _group=LOG_TAG exception=(e, catch_backtrace())`
  - `@debug "message" _group=LOG_TAG key=value`
- 必须用 `_group=LOG_TAG`，不要只写普通 `tag=` 键：Julia 的 `shouldlog` 只能看到 `group`，按文件过滤依赖 `_group`。
- 日志文本用英文；结构化信息优先放键值，不拼字符串。
- 禁止用 `println` / `@printf` 当日志；JSON/RPC 的 stdout 只属于协议。

### 级别

- `info`：状态切换与关键动作（启动、模型选择、会话创建/恢复、压缩开始/结束、工具注册、模式切换）。
- `warn`：可恢复异常（Provider 回退、重试、权限异常、截断）。
- `error`：失败（Provider 错误、工具失败、会话写失败、未捕获异常）。
- `debug`：高频/调试路径（逐 delta、SSE 行、参数归一细节）。
- 默认 `info`；`debug` 默认关闭。

### 输出与过滤

- 默认只写文件：`~/.pikit/agent/logs/app.log`。
- 路径优先级：`PIKIT_LOG_FILE` > `PIKIT_AGENT_DIR` > `~/.pikit/agent`。
- 默认级别 `info`；`PIKIT_LOG=debug` 全局；`PIKIT_LOG=ai_json=debug,coding_tools_bash=debug` 按 tag。
- stderr 默认关闭；`PIKIT_LOG_STDERR=1` 才镜像到 stderr。
- 文件 sink 打开或写入失败：向 stderr 警告一次，后续降级为 stderr-only，不得中断请求。
- JSON/RPC 的 stdout 只写协议；日志不得进入 stdout。
- 文件 sink 追加写，进程内加锁；不重复打开文件。

### 错误不静默

- 禁止裸 `catch`、`catch; nothing`、`try ... catch; end`。
- 预期缺失用显式分支（`ispath`、`=== nothing`）并 `@debug`。
- 重试前 `@warn`；最终失败 `@error`。

### 脱敏

- `info/warn/error` 禁止记录 `Authorization`、`x-api-key`、API key、完整请求体。
- `debug` 记录 payload 前必须脱敏。
- 错误消息保留状态码与端点，不保留凭据。

### 测试

- 测试用 `mktempdir()` / `PIKIT_AGENT_DIR`，不得写真实 `~/.pikit`。
- 用 `Logging.with_logger` 或临时文件捕获；断言 tag、级别与文件内容。
- 断言 JSON/RPC 模式 stdout 无日志。
