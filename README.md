# MakerGuard（造物护航）

MakerGuard 是一个面向 Windows、PowerShell 7 与 Codex 的开源只读预检和诊断工具，帮助开发者在改业务代码之前，先排查环境、npm 依赖、文本编码、换行和 PowerShell 参数传递问题，并生成可交给开发者自己 Codex 的完整处置任务单。

> English summary: MakerGuard is a read-only Windows/PowerShell/Codex project preflight and diagnostics skill. It identifies risks, attaches complete non-command resolution guidance, and can render a CodexTask handoff without installing, executing, or modifying the inspected project.

## 当前状态

- 当前版本：`V1.10-B1-CW0` 预览版。
- 支持环境：Windows 10/11、PowerShell 7。
- R0 开工预检：判断项目是 `READY`、`ACTIONS_REQUIRED`、`DECISIONS_REQUIRED` 还是 `BLOCKED`。
- D1/D2/D3 诊断：检查宿主工具、npm 依赖、文本字节和 PowerShell AST 风险。
- C0a 协议闸门：只允许登记过的代码、动作和合法字段组合进入公开报告。
- C0b 处置知识库：按来源和代码解释问题、场景差异、处理方式、版本证据、人工边界以及未来自动化资格。
- F0 报告场景匹配：读取一份既有 MakerGuard JSON 报告，把其中每次实际发射精确对应到 C0b 场景和完整处置集合。
- CW0 Codex Windows 交接：把精确问题、完整处方、Windows 约束、验证、回滚和停止条件整理成可直接交给目标 Codex 的任务单。
- 默认只读：不会联网、安装依赖、运行项目代码、启动服务、修改文件或部署。

这不是操作系统级沙箱，也不是自动修复器。它负责“检查、解释、开处方和交接”；具体命令与执行步骤由开发者自己的 Codex 在读取真实项目、重新取证并获得相应授权后完成。

## 能检查什么

| 能力 | 内容 |
| --- | --- |
| R0 开工预检 | Windows、PowerShell 7、Git、Node/npm、根级 `.editorconfig`、`.gitattributes` 和 npm 元数据 |
| D1 环境与依赖 | Git、Node、npm、Python、Java、Docker、WSL、lockfile 和直接依赖元数据 |
| D2 编码与换行 | UTF-8、BOM、GBK 兼容字节、CRLF/LF、非 ASCII 路径和匿名文件指纹 |
| D3 PowerShell 语义 | 语法错误、动态执行、整条命令字符串、`Start-Process -ArgumentList`、嵌套 shell 和原生 argv 风险 |
| C0a 输出合同 | 精确校验 218 个源限定代码、30 个动作、类别、严重度、状态、位置和汇总关系 |
| C0b 处置指导 | 精确覆盖 218 条代码解释、269 个具体场景、30 个动作和 156 个可复用处置方案 |
| F0 报告场景匹配 | 支持预检报告、诊断报告和两类调用错误；保留每次出现并返回精确 context，不做方案排名 |
| CW0 CodexTask | 输出完整、可复制的 Codex for Windows 处置交接单；不含具体命令，也不授予执行权限 |

首版不验证 pnpm、yarn 或 bun 的工具身份，也不完整解析 `.cmd`、`.bat`、`.sh` 或 `package.json` scripts。

## C0a 协议闸门有什么用

大白话说，之前各检查器会各自“报代码”，现在先有一份统一字典，再规定每个代码能出现在哪里、必须配什么类别和严重度、能带什么准备动作。预检或诊断生成报告后，必须先过这道闸门，才能显示给开发者。

这样可以拦住三类问题：拼写很像但根本不存在的代码、代码与严重度/动作对不上、汇总写着通过但明细其实有阻断。闸门失败时只返回固定内部错误，不把半真半假的报告继续交给下游工具。

它仍不是自动修复器。注册表与处置知识库中的 `executionAvailability` 固定为 `NOT_IMPLEMENTED`；这一版不会下载、安装、改配置、生成补丁或执行教程步骤。

## C0b 处置知识库有什么用

诊断代码只说明“发现了什么”，C0b 再回答“通常应该怎样处理”。它会说明问题原因、所需证据、版本冲突时的停止规则、处理完成后的验证方式，以及当前属于人工决定、人工处理、未来自动化候选还是暂不支持。

同一个代码可能出现在不同场景。例如“没有选择换行策略”既可能表示某项配置检查暂不适用，也可能表示开发前必须由用户作决定。C0b 会把这些场景分别列出；出现多个场景时返回 `CONTEXT_REQUIRED`，不会合并成一句可能误导小白的话。

C0b 不读取目标项目，因此单码查询不会替开发者选择具体场景。F0 可以读取一份既有 MakerGuard JSON 报告，按完整字段匹配实际场景；CW0 再把所有场景和处方整理成 CodexTask。具体安装命令、当前版本选择和执行由目标项目中的 Codex 重新取证后提出，C0c 时效化教程和 F1 自动修复器不再属于当前 MakerGuard 产品主线。

## 使用前要求

- Windows 10 或 Windows 11
- PowerShell 7（`pwsh.exe`）
- Git
- Node/npm 仅在检查 NodeNpm 项目时需要

## 安装为 Codex Skill

将 `skills/ship-ai-project-safely` 整个目录复制到 Codex 的 skills 目录。若设置了 `CODEX_HOME`，使用其中的 `skills`；否则使用 `%USERPROFILE%\.codex\skills`。

```powershell
$source = 'C:\path\to\MakerGuard\skills\ship-ai-project-safely'
$codexRoot = if ([string]::IsNullOrWhiteSpace($env:CODEX_HOME)) {
    Join-Path $env:USERPROFILE '.codex'
}
else {
    $env:CODEX_HOME
}
$destination = Join-Path (Join-Path $codexRoot 'skills') 'ship-ai-project-safely'

Copy-Item -LiteralPath $source -Destination $destination -Recurse
```

也可以不安装 Skill，直接运行下面的 PowerShell 入口。

## 开工前预检

```powershell
$preflightParameters = @{
    ProjectPath = 'C:\Projects\demo'
    ProjectType = 'NodeNpmPowerShell'
    TargetPlatform = 'CrossPlatform'
    LineEndingPolicy = 'LF'
    Format = 'Text'
}

& '.\skills\ship-ai-project-safely\scripts\invoke-preflight.ps1' @preflightParameters
```

可选值：

- `ProjectType`：`Unspecified`、`Generic`、`NodeNpm`、`PowerShell`、`NodeNpmPowerShell`
- `TargetPlatform`：`Unspecified`、`Windows`、`CrossPlatform`
- `LineEndingPolicy`：`Unspecified`、`LF`、`CRLF`
- `Format`：`Text`、`Json`

退出码：

- `0`：`READY / CONTINUE`，可以开始开发。
- `1`：需要决策、准备或解决阻断问题，保持 `HOLD`。
- `2`：调用参数、路径、schema 或工具内部失败。

## 已有项目诊断

```powershell
$diagnosticParameters = @{
    ProjectPath = 'C:\Projects\demo'
    Format = 'Text'
}

& '.\skills\ship-ai-project-safely\scripts\invoke-diagnostics.ps1' @diagnosticParameters
```

诊断格式包括：

- `Text`：固定的大白话摘要。
- `Json`：适合后续工具处理的严格 schema 输出。
- `DeveloperText`：额外显示经过清洗的项目相对路径和 D3 行列位置，仅适合本地查看，分享前必须复核。

## 查询某个问题的处理方式

处置查询只读取 MakerGuard 自己的可信注册表和知识库，不接受项目路径：

```powershell
$guidanceParameters = @{
    SourceSurface = 'DIAGNOSTIC_CODE'
    Code = 'SHELL.INVOKE_EXPRESSION'
    Format = 'Text'
}

& '.\skills\ship-ai-project-safely\scripts\get-resolution-guidance.ps1' @guidanceParameters
```

`SourceSurface` 可选值：

- `PREFLIGHT_REASON`
- `DIAGNOSTIC_CODE`
- `PREFLIGHT_INVOCATION_ERROR`
- `DIAGNOSTIC_INVOCATION_ERROR`

`Format` 可选 `Text` 或 `Json`。已登记代码查询成功统一退出 `0`，即使结果显示必须处理或需要选择场景；未知代码、非法输入、schema 或知识库内部失败退出 `2`。这个退出码只表示查询是否成功，不表示目标项目已经修好。

Text 和 Json 都会明确声明：没有读取项目、没有替用户选择场景、没有执行修复。`AUTOMATION_CANDIDATE` 也只表示未来可能自动化，当前仍不会执行。

## 按整份报告匹配处置场景并交给 Codex

先让预检或诊断入口生成 `Json`，并将那份 JSON 保存为本地普通文件。F0 只读取该报告和 MakerGuard 自己的可信资产，不会再打开被检查项目：

```powershell
$matchParameters = @{
    SourceReportPath = (Resolve-Path -LiteralPath '.\maker-guard-report.json').Path
    Format = 'CodexTask'
}

& '.\skills\ship-ai-project-safely\scripts\match-resolution-contexts.ps1' @matchParameters
```

支持四种来源：R0 预检报告、D1/D2/D3 诊断报告、预检调用错误、诊断调用错误。`Format` 可选 `Text`、`Json` 或 `CodexTask`。

F0 会保留每个检查项、准备动作和诊断 finding 的出现次数。同一个代码在不同检查项或动作里出现时不会合并；同一 finding 重复出现时也不会吞掉，只会复用相同的 `contextId`。合法的零问题诊断报告会返回空场景和 `NONE`。

退出码 `0` 只表示报告合法且精确匹配成功，即使结果包含 `REQUIRED`、人工决策或 `UNSUPPORTED`；非法路径、编码、JSON、协议、schema 或知识库失败返回 `2`。F0 不使用退出码 `1`。

结果固定声明：没有读取目标项目、没有验证报告真实性或新鲜度、没有给方案排序、没有执行授权。`selectionId` 和报告哈希只能证明“这次结果绑定了哪些字节与知识库版本”，不是数字签名，也不能证明项目当前已经修好。

### CodexTask 怎么用

`CodexTask` 是一份可以直接交给另一个 Codex 任务的处置单。它会完整列出每次问题出现、精确场景、原因、所有合法处方、版本证据要求、预期结果、验证、回滚和停止条件，同时固定写入 Codex for Windows 的安全执行约束。

开发者只需把 CodexTask 和目标项目路径一起交给自己的 Codex。目标 Codex 必须先读取目标仓库的 `AGENTS.md`、重新运行相关只读检查，并把信息分成已验证事实、推断和未知；任何写入、安装、项目代码执行、联网或发布前，仍要按目标项目规则提交确认稿并取得授权。

MakerGuard 不会把命令、下载地址、绝对项目路径、源码或凭据塞进 CodexTask，也不会替目标 Codex 猜项目版本。合法零问题报告只会输出 `ZERO_FINDING`，不会凭空制造修复任务；重复 finding 会保留每次出现，但复用同一个精确场景。

## 运行测试

```powershell
$testFiles = @(
    '.\tests\contracts\validate-contracts.ps1',
    '.\tests\contracts\validate-diagnostic-protocol.ps1',
    '.\tests\contracts\validate-resolution-catalog.ps1',
    '.\tests\contracts\validate-resolution-context-match.ps1',
    '.\tests\contracts\validate-codex-windows-handoff.ps1',
    '.\tests\diagnostics\validate-readonly-diagnostics.ps1',
    '.\tests\diagnostics\validate-encoding-diagnostics.ps1',
    '.\tests\diagnostics\validate-powershell-semantics.ps1',
    '.\tests\diagnostics\validate-preflight-readiness.ps1'
)

foreach ($testFile in $testFiles) {
    $testArgs = @('-NoLogo', '-NoProfile', '-File', $testFile)
    & pwsh.exe @testArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Test failed: $testFile"
    }
}
```

## 隐私与安全边界

- 不读取或保存 `.env`、密钥、令牌、SSH 私钥、数据库、生产备份或原始私密日志。
- 普通 Text/Json/CodexTask 报告不输出源码、配置正文或项目绝对路径。
- 不跟随重解析点跨越项目边界。
- 受控版本查询仍运行可信的本机工具，不代表操作系统级隔离。
- 如发现安全问题，请按照 [SECURITY.md](SECURITY.md) 私下报告，不要在公开 Issue 中附带漏洞细节或秘密。

## 参与贡献

提交改动前，请保持脚本只读边界，并运行上面的全部测试。增加代码或动作时，必须同步更新注册表、对应 schema、语义上下文和合同测试；增加仓库文件时也要同步更新精确文件白名单。

## 许可证

本项目采用 [MIT License](LICENSE)。
