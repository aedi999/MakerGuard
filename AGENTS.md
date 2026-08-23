# MakerGuard 项目规则

## 当前实施边界

- 当前已批准 V1.10-B1-CW0：在 F0 的可信匹配结果上增加 `CodexTask` 输出，把完整问题、处方和 Windows 执行约束交给目标项目中的 Codex；MakerGuard 自身仍不执行修复。
- CW0 继续只接受 `SourceReportPath` 和 `Format`，其中 `Format` 为 `Text|Json|CodexTask`；它不接受、读取、保存或推导 `ProjectPath`。
- `CodexTask` 必须完整保留每个 occurrence、context、代码解释、动作解释和 treatment 的全部字段；不得遗漏、合并、去重、排序、推荐或制造执行顺序。
- `CodexTask` 只包含可信注册表和处置知识库中的固定非命令式内容以及固定 Codex Windows 约束；不得复制来源报告自由文本、源码、绝对项目路径、URL、凭据或可复制 shell 代码块。
- 目标 Codex 必须重新取得项目路径、读取适用 `AGENTS.md`、验证新鲜证据、区分事实/推断/未知并先提交目标项目要求的确认稿；交接单自身不是写入、安装、项目代码执行、联网或发布授权。
- MakerGuard 的 `executionAvailability` 继续为 `NOT_IMPLEMENTED`；C0c 时效化教程和 F1 修复执行器退出当前 MakerGuard 产品主线，具体命令和执行由目标 Codex 在另一个授权边界内完成。
- 当前已批准 V1.9-B1-F0：在 C0a/C0b 权威集合上读取一份既有 MakerGuard JSON 报告，精确匹配报告实际发射的全部场景；它不读取目标项目、不排序或推荐方案，也不执行修复。
- F0 的公开入口只接受 `SourceReportPath` 和 `Format`；来源只能是合法的 R0 预检报告、D1/D2/D3 诊断报告或两类调用错误，且四种身份必须恰好命中一种。
- F0 对预检的每个 check 和 action 分别保留来源项；同码跨 check/action 不得合并。诊断 finding 按出现次数保留，重复 finding 可以复用同一 `contextId`，但不得去重来源出现次数。
- F0 必须完整返回匹配到的 context、复合键代码解释、所引用动作和全部合法 treatment；不得新增、遗漏、排序、推荐或生成执行顺序。合法零 finding 诊断报告返回空集合与 `NONE`，不得误报失败。
- F0 固定声明 `executionAvailability=NOT_IMPLEMENTED`、`authorizationStatus=NOT_GRANTED`、`freshnessStatus=NOT_VERIFIED` 和 `executionOrder=NOT_DEFINED`；报告哈希只绑定字节，不证明来源身份，执行前必须重新取证。
- F0 不包含时效化教程 C0c 或修复执行 F1；CW0 只把稳定处方交给目标 Codex，C0c/F1 不再是当前 MakerGuard 主线能力。
- V1.9-B1-C0b 已在 C0a 权威集合上建立完整处置知识库与只读代码查询；它只解释解决方向，不读取目标项目、不选择项目特定场景，也不执行修复。
- C0b 必须精确覆盖 218 个源限定代码解释、269 个发射场景绑定和 30 个公开动作解释；同码多场景必须返回 `CONTEXT_REQUIRED`，不得合并成一个结论。
- C0b 的处置模式只有 `USER_DECISION_REQUIRED`、`MANUAL_REQUIRED`、`AUTOMATION_CANDIDATE` 和 `UNSUPPORTED`；`AUTOMATION_CANDIDATE` 只表示未来候选，根级 `executionAvailability` 仍必须为 `NOT_IMPLEMENTED`。
- C0b 的公开入口只接受 `SourceSurface`、`Code` 和 `Format`，只读取可信注册表、catalog 与 schema；不得接受或推导 `ProjectPath`。
- C0b 的固定说明只能由封闭 `intentId` 与非命令式中文文本组成；禁止可复制命令、argv、绝对路径、URL、凭据输入、提权操作序列和时效化安装教程。
- C0b 的单码查询不选择项目特定场景；F0 只依据既有报告匹配精确场景。CW0 可输出目标 Codex 交接单，但仍不替目标 Codex选择或执行具体命令。
- V1.9-B1-C0a 已建立现有 R0 与 D1/D2/D3 的唯一诊断代码注册表、精确 schema 和公开入口语义闸门。
- C0a 只统一现有代码、动作、类别、严重度、状态及合法输出位置；不增加自动化等级、修复执行器、命令参数、补丁、下载、安装或教程正文，`executionAvailability` 必须为 `NOT_IMPLEMENTED`。
- C0a 的注册表键为 `(sourceSurface, code)`；92 个 R0 reasonCode、108 个诊断代码、11 个预检调用错误和 7 个诊断调用错误合计 218 项，另有 30 个 actionId。
- 预检与诊断入口必须在 Text/Json/DeveloperText 渲染前通过各自 schema 和 `scripts/validate-diagnostic-protocol.ps1`；未知代码或非法跨字段组合只能返回固定 INTERNAL_ERROR/退出码 2，不得输出部分正常报告。
- V1.8-OS0 已在基线中完成 MIT 开源准备，但仍未授权 git add、commit、创建远程仓库、联网发布或 push。
- 当前已批准 V1.8-B1-R0：在保留 V1.7-B1-D3 诊断能力的同时，新增开发开始前的只读开工预检。
- R0 只检查用户指定的本地项目根、Windows/PowerShell 7/Git，以及 NodeNpm 类别所需的 Node/npm；项目类别仅支持 Generic、NodeNpm、PowerShell 和 NodeNpmPowerShell。
- R0 只读取根级 .editorconfig、.gitattributes，以及 NodeNpm 类别的 D1 安全依赖元数据；首版不探测 pnpm、yarn 或 bun 工具身份。
- R0 的 Unspecified 输入必须返回 DECISIONS_REQUIRED/HOLD，不得猜测项目类型、目标平台或 LF/CRLF 策略。
- D1 能力只允许解析工具路径和版本，读取项目根目录的 package.json、标准 lockfile 以及直接依赖的 package.json/version。
- D2 能力只允许读取安全扩展名白名单内的本地文本字节，用于识别 UTF-8/GBK 兼容字节/BOM、换行类型、非 ASCII 路径计数和匿名文件指纹。
- D3 只允许用 PowerShell AST 静态解析安全范围内的 .ps1/.psm1/.psd1，识别语法错误、动态执行、整条命令字符串、Start-Process ArgumentList、嵌套 shell 字符串、手工包引号和 --%。
- D3 的 DeveloperText 只允许显示经过边界校验和控制字符转义的项目相对路径、行列号、固定规则说明及安全建议；Text/Json 中的项目文件路径继续匿名。
- D3 不完整解析 .cmd/.bat/.sh 文件或 package.json scripts；这些属于 D4。未收到对应版本的明确确认前，不得开始 D4 或其他 B1 模块。
- R0 只生成检查结果和准备清单；C0b/F0/CW0 只提供离线处置说明、场景匹配和 AI 交接，仍不自动创建配置、安装依赖或执行准备动作。
- 不得把计划、文档或 Agent 自述当成实现与验证证据。

## V1.10-B1-CW0 Codex Windows 处置交接合同

- 输入：复用 `scripts/match-resolution-contexts.ps1`；公开参数仍只有绝对本地 `SourceReportPath` 和 `Format`，新增格式值仅为 `CodexTask`，所有 F0 路径、编码、隐私、身份和预算门禁保持不变。
- 输出：交接单必须包含固定权威边界、turn-based 循环合同、Codex for Windows 约束、F0 元数据、全部 occurrence、全部唯一 context、全部复合键代码解释、全部引用动作及全部 treatment 细节。
- 完整性：occurrence 标识使用 `(sourceKind, sourceSequence)` 复合键；每个集合的开始标记数量必须与 F0 summary 一致。重复 finding 保留 occurrence，合法零 finding 只能输出 `ZERO_FINDING`，不得制造修复任务。
- 处方：每个 treatment 必须保留适用对象、目标、handling mode、风险、批准、可逆性、完整版本政策、前置证据、意图步骤、预期产物、验证、回滚、停止条件和人工边界；不得生成具体命令、下载地址或版本猜测。
- Codex：交接单必须要求目标 Codex 读取目标仓库规则、重新取证、先计划和申请授权，再由目标 Codex 生成当前环境适用的具体步骤；MakerGuard 不承担执行、验证者或授权者身份。
- Windows：固定要求 PowerShell 7、真实命令身份核对、原生 argv 数组、`-LiteralPath`、显式 UTF-8、原生退出码检查、单一命令解析器和敏感路径保护；不得建议静默回退 5.1、`Invoke-Expression`、多层 shell 猜引号、用代码页代替文件编码或全局放宽 Git 身份边界。
- 结果：合法 `CodexTask` 与 Text/Json 一样退出 0，但只表示报告验证、场景匹配和交接渲染成功；非法输入固定退出 2 且不得输出部分交接单，仍不使用退出码 1。
- 预算：CodexTask 输出不超过 512 KiB，可信资产、来源和输出合计不超过 3 MiB；专项合同和完整合同各不超过 600 秒。超限时完整失败，不得截断处方。
- 权限：只允许本仓库确认文件的文本补丁、本地只读验证、任务自有临时夹具和无泄漏冷启动 Codex 测试；不得读取任一真实目标项目、联网、安装、执行项目代码、改系统设置、暂存、提交或发布。
- 幂等：相同来源字节和可信资产必须产生字节一致的 CodexTask；运行前后目标夹具与冻结仓库文件的集合、字节和修改时间保持不变。
- 停止：任一完整性、隐私、零/重复 occurrence、Windows 约束、权限声明、输出预算、旧能力回归、标准 Skill 校验、冷启动使用或最终范围快照失败时保持 HOLD，不开始执行器或其他模块。

## V1.9-B1-F0 报告场景匹配合同

- 输入：使用 `scripts/match-resolution-contexts.ps1`，只接受一份本地绝对路径的严格 UTF-8 无 BOM JSON 普通文件和 `Text|Json|CodexTask` 格式；拒绝 UNC、映射网络目录、重解析点、ADS、明显敏感路径、重复 JSON 字段、超限文件和非法编码。
- 身份：必须独立验证 `PREFLIGHT_REPORT`、`DIAGNOSTIC_REPORT`、`PREFLIGHT_INVOCATION_ERROR`、`DIAGNOSTIC_INVOCATION_ERROR` 四种协议身份，并且恰好一种通过；未知代码、非法组合或多重/零身份失败关闭。
- 匹配：每个来源 occurrence 必须唯一对应 C0a 的完整 emission tuple 和 C0b 的 `contextId`；预检 check/action 分开，诊断重复 finding 保留出现次数，匹配 context 只按 `contextId` 复用。
- 输出：分别返回 `sourceOccurrences`、`matchedContexts`、`codeDefinitions`、`actionDefinitions` 和 `treatmentDefinitions`；代码键必须是 `(sourceSurface, code)`，引用集合必须恰好完整且无孤儿。
- 权威：`selectionId` 由 selector 版本、来源报告哈希、registry 哈希和 catalog 哈希按大端长度前缀组成后计算 SHA-256；哈希不是签名，不证明作者、生成环境、时效或目标项目当前状态。
- 处置：只汇总 `NONE|OPTIONAL|REQUIRED` 和 REQUIRED 场景涉及的既有 handling mode；不得把 `AUTOMATION_CANDIDATE` 写成当前可执行，不得排序、推荐、合并、丢弃 treatment 或生成命令。
- 结果：合法报告统一退出 0，即使原报告为 HOLD、场景为 REQUIRED、需要用户决策或暂不支持；非法路径、输入、schema、语义、预算或内部失败退出 2；F0 不使用退出码 1，也不表示项目已经解决。
- 预算：来源报告不超过 256 KiB、匹配 schema 不超过 256 KiB、来源 occurrence 不超过 512、唯一 context 不超过 269、输出不超过 512 KiB；可信资产、来源和输出合计不超过 3 MiB，完整测试不超过 600 秒。
- 权限：只读取一份来源报告和本仓库可信资产；不得读取目标项目、联网、安装、执行项目代码、修改系统设置、写入目标项目、暂存、提交或发布。测试只可使用任务自有临时夹具。
- 幂等：相同来源字节与相同可信资产必须产生相同输出；公开入口在最终输出前重新核对所有已读资产的长度、修改时间和哈希，并且只写一次 stdout。
- 停止：任一来源身份、精确匹配、schema、语义 mutant、隐私、预算、旧能力回归、标准 Skill 校验、独立使用演练或最终范围快照失败时保持 HOLD，不开始任何执行能力。

## V1.9-B1-C0b 处置知识库合同

- 权威：`assets/resolution-catalog.v1.json` 必须与 C0a 注册表精确对应；代码解释键为 `(sourceSurface, code)`，场景绑定使用完整 emission tuple 的规范化 SHA-256 `contextId`。
- 覆盖：恰好 218 条代码解释、30 条动作解释和 269 条场景绑定；处置定义不超过 256 个，每个场景最多 4 个处置方案，所有代码、动作、场景和处置均不得遗漏、重复或形成孤儿。
- 场景：`PASS`/`NOT_APPLICABLE` 映射 `NONE`，`GUIDANCE`/`INFO` 映射 `OPTIONAL`，其余既有阻断、动作、错误与警告映射 `REQUIRED`；`NONE` 只能带 `noActionReason`，不得带 treatment。
- 查询：使用 `scripts/get-resolution-guidance.ps1`；已知代码统一退出 0，即使处置为 REQUIRED 或需要上下文选择；未知代码、参数、schema、语义或内部失败退出 2。退出码不得表示项目已经解决。
- 防误选：一个代码存在多个合法场景时必须返回 `selectionStatus=CONTEXT_REQUIRED`、全部场景元组及固定未读取项目提示；C0b 不得替用户选择、排序或执行项目特定方案。
- 版本：只允许按项目声明、lockfile、已安装元数据和已选配置描述证据优先级；缺失、冲突、跨主版本、不可信来源或无法验证兼容性时必须停止，不得写“最新版”或自动升级、降级。
- 自动化：`AUTOMATION_CANDIDATE` 必须非 RED、需要版本化批准、可逆性为 PROVEN，并声明预期产物类别、验证、回滚和停止条件；RED、提权、秘密或远程动作只能人工处理或标为不支持并逐项批准。
- 内容：步骤只允许 schema 枚举的 `intentId` 和单行非命令式说明；字段和文本双重门禁必须拒绝 executable、args、script、patch、download、install、url、command、argv、命令片段、绝对路径、URL、凭据输入及提权序列。
- 循环：turn-based；一次登记代码查询、无自动重试、最长 120 秒；只读 GREEN 权限，零网络和外部费用；未知、冲突或过时证据立即停止；相同 catalog 与输入必须给出相同输出且不产生状态。
- 预算：catalog 不超过 1 MiB；每个 schema 和单份报告不超过 256 KiB；registry、catalog、所需 schemas 与单份报告合计不超过 2 MiB；完整测试不超过 600 秒。
- 权限：只允许本仓库已确认 11 个文件的文本补丁、本地只读验证和临时内存夹具；不得联网、安装、读取目标项目、执行项目代码、修改系统设置、暂存、提交或发布。
- 幂等：公开查询和合同测试不得改变可信资产或任何目标项目；除本块 6 个新增和 5 个修改文件外，既有仓库文件字节与修改时间必须保持基线。
- 停止：任一新 schema、catalog 语义、内容安全 mutant、真实 Text/Json 查询、既有 C0a/D1/D2/D3/R0 回归、标准 Skill 校验或最终范围快照失败时保持 HOLD，不开始任何执行能力。

## V1.9-B1-C0a 诊断协议合同

- 权威：`assets/diagnostic-registry.v1.json` 是现有代码、动作和发射上下文的机器权威；对应 registry schema、调用错误 schema、R0/D3 报告 schema 与注册表必须集合一致。
- 成功：注册表保持 218 个源限定代码、30 个动作和 269 个发射上下文；两个真实入口及 schema-valid 反例均通过合同测试，生产者变异在渲染前被拦截。
- 失败：缺失、重复、断链、错误 HOST 后缀、非法 status/category/severity/location/action/artifact、汇总不一致或 schema 漂移时必须失败关闭。
- 预算：代码不超过 256、动作不超过 64、发射上下文不超过 512；注册表不超过 512 KiB，每个新 schema 和报告不超过 256 KiB，注册表、schema 与单份报告合计不超过 1280 KiB。
- 权限：只允许当前仓库内已确认文件的文本补丁、本地只读探测和临时内存/测试夹具；不得联网、安装、执行被检查项目代码、修改系统设置、暂存、提交或发布。
- 幂等：公开入口与合同测试不得改变被检查项目文件；除本块确认的 13 个文件外，仓库既有文件字节必须保持基线不变。
- 停止：任一新合同、既有 D1/D2/D3/R0 回归、标准 Skill 校验或最终文件快照失败时保持 HOLD，不开始 C0b/F0。

## V1.8-OS0 开源准备合同

- 范围：提供根级中文使用说明、标准 MIT License、安全报告方式、秘密/构建产物忽略规则，以及严格 UTF-8/LF 基线。
- 成功：公开文件无占位符和本机绝对路径；合同精确白名单包含全部公开文件；全量合同、D1、D2、D3、R0 测试通过；仓库自身 R0 预检不再因根配置缺失而失败。
- 失败：许可证文本不完整、README 使用方法与实际入口不一致、SECURITY.md 鼓励公开披露敏感细节、根配置不满足 R0、合同或回归失败时均保持 HOLD。
- 权限：只允许当前工作区内的文本补丁和本地只读测试；不得联网、安装、暂存、提交、创建 GitHub 仓库、配置远程或推送。
- 幂等：重复验证不得改变项目文件；除本块明确列出的8个文件外，既有文件字节必须保持基线不变。
- 停止：发现疑似秘密、第三方版权归属不明、Git 身份需要外部选择、测试失败或授权范围漂移时停止发布准备并报告。

## V1.8-B1-R0 开工前预检合同

- 入口：使用 scripts/invoke-preflight.ps1；ProjectType 为 Unspecified、Generic、NodeNpm、PowerShell 或 NodeNpmPowerShell，TargetPlatform 为 Unspecified、Windows 或 CrossPlatform，LineEndingPolicy 为 Unspecified、LF 或 CRLF。
- 结果：READY 才能返回 CONTINUE/退出码 0；ACTIONS_REQUIRED、DECISIONS_REQUIRED 或 BLOCKED 均返回 HOLD/退出码 1；调用、路径、内部或 schema 失败返回 2。
- 输出：Text 只显示固定说明和固定动作；Json 必须通过 preflight-report.schema.json，不得包含绝对项目路径、配置正文、源码、原始异常或任意消息字段。
- 预算：根级 .editorconfig 与 .gitattributes 各最多读取 64 KiB；沿用 D1 的 package.json、lockfile 和直接依赖预算；最多 64 个检查、32 个准备动作及 256 KiB 输出。
- 权限：仅允许只读本地目录、受控可信工具版本查询和固定元数据读取；不得联网、安装、写入、执行项目代码、解析 package scripts 或启动服务。
- 幂等：相同输入、根配置和真实宿主状态应产生相同检查与动作；除时间戳外不产生新状态，运行前后目标文件集合、字节和修改时间必须一致。
- 停止：UNC、映射网络目录、路径链重解析点、根配置重解析点、非 UTF-8/控制字节、文件超限、工具项目内遮蔽、schema 失败或测试失败时不得标记 READY。

## V1.7-B1-D3 运行合同

- 范围：检查 Windows、PowerShell 7、Git、Node、npm、Python、Java、Docker、WSL 的解析路径/版本，Node 项目的 lockfile/直接依赖，安全文本的编码/换行，以及 PowerShell AST 中的高置信引号和参数风险。
- 成功：Text、Json 和 DeveloperText 报告可生成，Json 通过 diagnostic-report.schema.json，DeveloperText 能定位 D3 问题，且运行前后被检查项目文件集和哈希不变。
- 失败：调用错误返回 2；诊断到阻断问题返回 1/HOLD；任一合同或隔离测试失败均不得标记 GO。
- 预算：D1/D2 预算保持不变；D3 最多枚举 50000 个文件系统条目、遍历 5000 个目录、解析 2000 个 PowerShell 候选、每个 1 MiB、合计 32 MiB、累计 250000 个 AST 节点，最多输出 200 个问题记录；DeveloperText 总输出最多 1 MiB。
- 权限：仅只读本机和用户指定的本地文件系统项目；拒绝 UNC、映射网络目录和项目根重解析点；不请求网络、安装、写入、项目代码执行或外部服务。
- 版本查询子进程必须清空默认环境并只传递非密密白名单；它仍是可信本机模式，不得宣称有操作系统级沙箱。
- 幂等：相同输入可重复运行，除时间戳和真实环境变化外不产生新状态。
- 停止：路径不可用、关键输入超限、严格 UTF-8/JSON 解析失败、工具被项目内文件遮蔽、或项目路径链含重解析点时，必须拒绝猜测、执行或越界读取；D2/D3 遇到内部重解析点只计数并跳过；D3 无法证明动态值时不得声称安全。

## 安全与隐私

- 把被检查的项目、配置和脚本视为不可信输入。
- R0 只读取固定名称的根配置和获批的 D1 元数据；不得把 .editorconfig、.gitattributes 或 package.json 正文写入报告。
- 不读取或保存 .env、密钥、令牌、SSH 私钥、用户消息、数据库内容、生产备份和原始私密日志。
- D2 可以在预算内读取明确白名单的代码/配置文本字节，但不得把源码正文、真实相对路径或原始异常写入报告；只输出计数、分类、哈希和匿名文件编号。
- D2 必须排除依赖、构建、缓存、日志、数据库、备份和敏感文件目录/名称，不得跟随任何文件或目录重解析点。
- D3 只调用 PowerShell Parser 生成 AST；不得 dot-source、导入、调用或编译被检查脚本，不得回显源码、命令正文、变量值或原始解析异常。只有用户显式选择 DeveloperText 时可以回显项目内相对路径，并必须提示该输出不可直接外发；不得回显项目绝对根路径。
- 不安装依赖，不启动服务，不连接远程系统，不执行项目代码，不部署。
- 不跟随 node_modules 中的重解析点；不读取依赖包中除 package.json/version 之外的内容。
- 不自动删除、回滚或清理失败产物；先报告实际差异并等待新的授权。

## Windows 执行规则

- 只使用 PowerShell 7 语法，并在非简单命令前确认目标程序解析结果。
- 直接调用目标可执行文件，参数使用字符串数组传递。
- 禁止 Invoke-Expression、复杂多层 shell 字符串和手工拼接 JSON。
- 修改项目文件只能使用补丁工具；关键文本使用 UTF-8。
- 重要原生命令后检查 LASTEXITCODE。

## 合同与验证

- 将 phase 与 disposition 作为两个独立维度。
- HOLD 不得直接进入 EXECUTE；GO 只能由验证器证据产生。
- 风险按动作的最大可能副作用判断，不能按命令名称判断。
- 每个后续块都必须先定义范围、成功条件、失败条件、预算、权限、幂等性和停止条件。
- 任一关键验证失败时，当前块不得进入 GO，也不得自动开始下一块。
- “标准 Skill 校验”指部署环境自带的 Codex skill 结构校验（例如 quick_validate.py 标准校验器），由部署方在集成或发布前执行；该校验器不随本仓库分发，仓库合同测试不运行它（validate-contracts.ps1 固定报告 NOT_RUN_BY_THIS_CONTRACT）。部署前必须确认该校验器的来源、版本与执行位置，未执行或来源不明时不得声称已通过该校验。
