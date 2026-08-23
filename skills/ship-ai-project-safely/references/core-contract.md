# MakerGuard 核心合同 V1.4

本文件解释人类可读的核心合同。机器可执行的规范来源是
assets/state-machine.v1.json 及同目录 schema；两者冲突时停止并进入 HOLD。

## 1. 循环合同

- loop_type：goal-based。
- trigger：用户要求检查、修复、构建、预览、交付或发布明确项目。
- scope：只处理指定项目根目录和当前获批范围。
- success_predicate：批准的检查全部由验证器通过，并形成结构化收据。
- stop_cap：最多三次尝试、相同错误零次无变化重试、一个并发动作、外部费用为零。
- verification：使用真实工具、文件身份、测试、构建或界面证据。
- permissions：默认 inspect-only；任何写入或项目代码执行必须批准。
- escalation：范围漂移、证据不足、秘密风险、重复根因或缺少恢复条件时停止。
- idempotency：绑定 projectId、runId、actionId、计划哈希、基线哈希和事件链。

具体时间、扫描数量和输出字节预算必须由后续模块版本化提供；缺失时不得执行。

## 2. 双维状态

phase 只表示流程位置：

- DISCOVER
- CLASSIFY
- PLAN
- APPROVAL
- EXECUTE
- VERIFY
- DELIVER
- CLOSED

disposition 只表示处置结果：

- CONTINUE
- HOLD
- NEEDS_FIX
- NEEDS_DECISION
- BLOCKED
- NO_GO
- GO
- CANCELLED

状态记录必须同时包含 phase、disposition、reasonCode、evidenceRefs、resumable、
resumeFrom 和 attempt。不得用一个字段同时表达阶段与结果。

每条转换必须精确声明 fromPhase、fromDisposition 和 actor，不存在处置通配符。
actor 只能是 PROBE、CLASSIFIER、USER、PLANNER、APPROVAL_GATE、RUNNER、VERIFIER
或 RECEIPT。只有 `(APPROVAL, CONTINUE, APPROVAL_GATE)` 可以进入 EXECUTE。每个可达且
非 CLOSED 的状态对必须至少有一个合法后继，不能形成无收据的死状态。

## 3. 不变量

- HOLD_NO_EXECUTE：HOLD 不得直达 EXECUTE。
- GO_ONLY_BY_VERIFIER：只有 VERIFIER 可以设置 GO。
- CLOSED_TERMINAL：CLOSED 不得产生新的执行转换。
- APPROVAL_REQUIRED_FOR_EXECUTE：只有 APPROVAL 可进入 EXECUTE。
- NO_UNCHANGED_RETRY：错误指纹无变化时停止，不重复执行。
- MAX_ATTEMPTS_THREE：attempt 不得大于 3。
- ONE_ACTIVE_ACTION：同一项目最多一个活动动作。

## 4. 执行模式

inspect-only 是默认模式，只允许确定性只读探针，不运行项目脚本、不写目标项目、
不访问远程系统。

trusted-local 必须先批准。它允许执行本地项目代码，但不是操作系统级沙箱，只能约束
计划、前置状态和事后证据，不能保证任意子进程没有范围外副作用。

isolated 是未来能力，需通过 Windows Sandbox、容器或等价隔离实现。本版本不得宣称
已具备该能力。

## 5. 风险与批准

风险取动作可能副作用的最高等级：

- GREEN：无目标写入、无远程访问、无秘密内容读取。
- YELLOW：本地可恢复写入，或运行受信项目代码。
- RED：删除、远程系统、生产、数据库、部署、付费或不可逆操作。

命令名称不决定风险。npm run test 和 npm run build 都能执行任意项目代码，因此至少
是 YELLOW；如果其真实脚本包含删除或部署，则按 RED 处理。

批准分为三层：

1. ArchitectureConfirmation：确认产品和架构方向。
2. ImplementationPlan：确认 MakerGuard 仓库自身的具体实施范围。
3. RuntimeActionPlan：确认 MakerGuard 对某个目标项目的具体动作。

批准必须绑定版本、范围和基线。任一实际动作偏离批准范围时停止，不推定授权延续。

## 6. 恢复与重放

事件只能追加，不得覆盖。sequence 为 0 时 previousEventHash 必须为 null；sequence
大于 0 时 previousEventHash 必须是前一事件的 SHA-256，且必须恰好比项目状态中的末序号
增加 1。改变状态的事件必须引用 transitionId，并让来源状态、目标状态、producer、
eventType 和 reasonCode 分别匹配转换的 from、to、actor、event 和 guardCode。无法确认
某个动作是否完成时进入 HOLD，不自动重放。

同一 projectId 同一时间只能有一个活动租约。租约嵌套在 currentRun 中，不重复保存
runId。currentRun 必须声明 DIAGNOSTIC 或 CHANGE，并保留类型化的 planHash、
baselineHash、approvalId 和 lastActionId。租约疑似陈旧时只报告，不自动删除。

项目状态的 lastEventSequence 为 -1 时 lastEventHash 必须为 null；否则必须为 SHA-256。
跨事件与项目状态的 projectId、runId、sequence、hash、phase 和 disposition 一致性由
语义验证器检查，不能只依赖单文件 schema。

恢复不是无条件承诺：可恢复操作先建立恢复点；无法证明可恢复的动作不得自动执行。

## 7. 验证权威

执行器和失败分类规则只记录事实或提出下一步处置，不负责宣布成功，也不能设置 GO 或
NO_GO。验证器从当前事实重新取证，并且只有验证器可以设置 GO 或 NO_GO。证据 fact 是
以 kind 为判别字段的互斥联合，不得夹带其他 kind 的载荷。GO 收据必须包含 PASS 且不能
包含 FAIL 或 SKIP；NO_GO 收据必须包含 FAIL。Agent 可以解释收据，但不得直接创建或
改写最终结论。

诊断型任务可以从 CLASSIFY 进入 DELIVER，但 DELIVER 必须经过验证器收据门禁后才能
以 GO 关闭。VERIFY 成功进入 `(DELIVER, GO)`，失败进入 `(DELIVER, NO_GO)`；二者
只能保持原处置进入 CLOSED。CLOSED 只接受 GO、NO_GO 或 CANCELLED，且不可恢复。

## 8. C0a 诊断协议权威

V1.9-B1-C0a 不增加新诊断能力，也不执行修复。它把 R0、D1、D2、D3 已经会产生的
reasonCode、diagnostic code、invocation error 和 actionId 收敛成机器可校验的统一合同。
代码的身份键是 `(sourceSurface, code)`，不能因为两个入口用了相同字符串就把它们当成
同一种错误。

`assets/diagnostic-registry.v1.json` 是现有代码和合法发射上下文的权威：92 个 R0
reasonCode、108 个诊断代码、11 个预检调用错误、7 个诊断调用错误，共 218 个源限定
代码；准备动作另有 30 个 actionId。`executionAvailability` 固定为
`NOT_IMPLEMENTED`，不得从“登记了动作”推导出“工具会执行动作”。

两个公开入口必须在任何 Text、Json 或 DeveloperText 渲染前完成两层校验：先验证对应
schema，再由 `scripts/validate-diagnostic-protocol.ps1` 验证代码、check/status、
category/severity、报告位置、动作字段、汇总状态和处置之间的关系。调用错误也必须先形成
类型化对象并通过专用 schema。任何未知代码、断链或非法组合都失败关闭为固定
INTERNAL_ERROR 和退出码 2，不得继续输出部分正常报告。

代码项最多 256、动作最多 64、发射上下文最多 512；注册表最多 512 KiB，每个新 schema
与单份报告最多 256 KiB，注册表、所需 schema 和单份报告合计最多 1280 KiB。C0a 不得
包含自动化等级、修复变体、执行器 ID、argv、补丁、下载、安装或教程正文。

## 9. C0b 处置知识库

V1.9-B1-C0b 在 C0a 的既有集合上增加离线处置说明，不读取目标项目，也不增加诊断能力。
`assets/resolution-catalog.v1.json` 必须精确覆盖 218 个 `(sourceSurface, code)` 解释、
30 个 actionId 解释和 269 个完整发射场景绑定。每个 `contextId` 都是完整 emission tuple
规范化字符串的 SHA-256；校验器必须重新计算，不能信任生产者填写的编号。

代码级解释不能代替场景级判断。同一个代码只要存在多个合法场景，查询就返回
`CONTEXT_REQUIRED` 和全部变体，并固定声明没有读取项目、没有选择场景、没有执行修复。
已知代码查询统一退出 0；未知输入、schema、语义或内部失败退出 2。退出码只表示查询器
是否成功，不能表示项目已经解决。

场景处置要求从 C0a tuple 确定性派生：预检 `PASS`、`NOT_APPLICABLE` 为 `NONE`，
`GUIDANCE` 为 `OPTIONAL`，其余动作、决策和阻断状态为 `REQUIRED`；诊断 `INFO` 为
`OPTIONAL`，`WARNING` 和 `ERROR` 为 `REQUIRED`；调用错误为 `REQUIRED`。`NONE`
不得绑定 treatment，只能给固定 `noActionReason`。

处置模式只有 `USER_DECISION_REQUIRED`、`MANUAL_REQUIRED`、`AUTOMATION_CANDIDATE`
和 `UNSUPPORTED`。用户决策只能产出决策记录，不得宣称文件变更；未来自动化候选必须非
RED、绑定版本化批准、证明可逆，并声明预期产物类别、验证、回滚和停止条件。RED、提权、
秘密或远程动作只能人工处理或标为不支持，并要求逐项批准。无论模式如何，根级
`executionAvailability` 始终为 `NOT_IMPLEMENTED`。

版本说明只允许定义证据优先级：项目声明、lockfile、已安装元数据和用户选择的配置。
缺失、冲突、跨主版本、不可信来源或无法证明兼容性时停止并要求更多证据或用户决定；
不得写入“最新版”结论，也不得自动升级或降级。

C0b 步骤只允许封闭 `intentId` 和单行非命令式中文说明。schema 与语义门禁同时拒绝
可执行字段、命令片段、argv、绝对路径、URL、凭据输入、提权序列、下载、安装、补丁和
时效化教程。F0 只根据既有报告匹配精确场景，不会排序或推荐方案；CW0 可以把完整稳定
处方交给目标 Codex，但具体命令、当前版本选择和执行仍必须由目标 Codex 重新取证并取得
目标项目授权。C0c 时效化教程和 F1 修复执行器不再属于当前 MakerGuard 产品主线。

C0b 使用 turn-based 单轮查询：一次输入、无自动重试、最长 120 秒、GREEN 只读权限、
零网络和外部费用；未知、冲突或过时证据立即停止。相同 catalog 与输入必须生成相同输出，
不创建状态。catalog 不超过 1 MiB，每个 schema 和单份报告不超过 256 KiB；registry、
catalog、所需 schemas 与单份报告合计不超过 2 MiB。

## 10. F0 报告场景匹配

V1.9-B1-F0 只接收一份既有 MakerGuard JSON 报告。公开入口是
`scripts/match-resolution-contexts.ps1`，参数只有绝对本地 `SourceReportPath` 和
`Text|Json|CodexTask`。它读取来源报告与可信 registry、catalog、schema，不读取目标项目，也不
调用预检、诊断、项目代码、网络、安装器或修复器。

来源报告必须在 `PREFLIGHT_REPORT`、`DIAGNOSTIC_REPORT`、
`PREFLIGHT_INVOCATION_ERROR`、`DIAGNOSTIC_INVOCATION_ERROR` 四种协议身份中恰好
命中一种。输入必须是 256 KiB 内严格 UTF-8 无 BOM、无重复字段的 JSON 普通文件；UNC、
映射网络目录、重解析点、ADS 和明显敏感路径均失败关闭。

F0 以 occurrence 为输入单位。每个预检 check 与每个 preparation action 各保留一条；即使
两者代码相同也不能合并。每个诊断 finding 按数组位置保留，重复 finding 复用同一个
`contextId`，但不能减少 occurrence 数。合法的零 finding 诊断报告返回空 occurrence、
context、代码和处置集合，整体要求为 `NONE`。

每条 occurrence 必须唯一匹配 C0a 的完整 emission tuple，并通过该 tuple 的规范化
SHA-256 `contextId` 连接 C0b。输出分离 `sourceOccurrences`、`matchedContexts`、
`codeDefinitions`、`actionDefinitions` 和 `treatmentDefinitions`；复合代码键、引用动作和
全部 treatment 必须恰好完整，不得多、少、断链、合并、排序或推荐。

`selectionId` 对 selector 版本、来源报告 SHA-256、registry SHA-256 和 catalog SHA-256
分别编码大端 32 位长度前缀后计算 SHA-256。它只是确定性的字节绑定，不是签名；不能证明
报告作者、生成环境、时效或目标项目当前状态。输出固定为
`executionAvailability=NOT_IMPLEMENTED`、`authorizationStatus=NOT_GRANTED`、
`freshnessStatus=NOT_VERIFIED`、`executionOrder=NOT_DEFINED`，执行前必须重新取证。

合法来源统一退出 0，即使原报告为 HOLD、匹配要求为 REQUIRED、需要用户决定或处置模式为
UNSUPPORTED；路径、编码、JSON、协议、schema、语义、预算或内部错误退出 2。F0 不使用
退出码 1。来源 occurrence 最多 512、唯一 context 最多 269、输出最多 512 KiB，可信
资产、来源与输出合计最多 3 MiB；同一来源字节与可信资产必须生成相同输出，且不得产生状态。

## 11. CW0 Codex Windows 处置交接

V1.10-B1-CW0 不增加诊断代码、场景、处方或执行能力。它只为 F0 已通过 schema 和语义校验
的同一内存报告增加 `CodexTask` 渲染，因此 Text、Json 与 CodexTask 共享唯一 C0a/C0b
权威，不得复制或维护第二套答案。

CodexTask 的接收者是目标项目中的 Codex。交接单固定声明 MakerGuard 的
`executionAvailability=NOT_IMPLEMENTED`、`authorizationStatus=NOT_GRANTED`、
`freshnessStatus=NOT_VERIFIED`、`executionOrder=NOT_DEFINED`，并增加
`targetCodexExecutionStatus=NOT_STARTED`。目标项目路径必须由用户在接收任务中单独提供；
CW0 不接受、读取、保存或推导 `ProjectPath`。

交接单按 `(sourceKind, sourceSequence)` 复合键逐条保留 occurrence；随后逐一输出唯一
context、复合键代码解释、引用动作和完整 treatment。每份 treatment 必须包含适用对象、
开发者目标、handling mode、未来风险、批准策略、可逆性、完整版本政策、前置证据、所有
意图步骤、预期产物类别、验证意图、回滚、停止条件和人工边界。合法零 finding 只输出
`ZERO_FINDING`；重复 finding 保留 occurrence 而复用 context。任何集合不得为压缩篇幅而
删减、合并、排序、推荐或截断。

CodexTask 只使用可信 registry/catalog 的封闭字段和固定交接文案，不复制来源报告的 title、
explanation、safeAction、evidence 或其他自由文本。输出不得包含项目绝对路径、URL、凭据、
源码、配置正文或可复制 shell 代码块。它可以声明稳定的 Windows 约束，但不能生成项目
专用命令、下载地址、补丁或时效版本结论。

固定 Windows 约束要求目标 Codex 使用 PowerShell 7，核对真实工具解析路径和版本，以参数
数组调用原生程序，路径优先 `-LiteralPath`，显式处理 UTF-8 和原生退出码，只经过一个命令
解析器，并保持敏感路径与 Git 身份边界。不得静默回退 Windows PowerShell 5.1、使用
`Invoke-Expression`、用多层 shell 字符串猜引号、把代码页当成文件编码修复或全局放宽
`safe.directory`。

目标 Codex 使用 turn-based 循环：用户提供项目后先读取适用 `AGENTS.md` 并重新取证，把
信息分为已验证事实、推断和未知，再按处方前置条件起草目标项目要求的版本化确认稿。任何
写入、安装、项目代码执行、联网或发布必须在目标项目权限模型下另行授权。授权后由目标
Codex 生成当前环境适用的具体步骤，最多三轮修改与完整复验；没有新证据的相同失败不得
重试。缺少版本证据、回滚、权限或发生隐私风险和范围漂移时必须停止。

CodexTask 与其他 F0 格式共享 512 KiB 输出和 3 MiB 聚合预算；放不下完整交接单时返回
`MATCH_OUTPUT_TOO_LARGE`/退出码 2，不得部分输出。相同来源字节与可信资产必须产生字节
一致的交接单。成功退出 0 只表示验证、匹配和渲染成功，不表示项目已修复或已经授权。
