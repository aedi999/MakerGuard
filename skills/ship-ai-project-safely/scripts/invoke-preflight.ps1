[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProjectPath,
    [string]$ProjectType = 'Unspecified',
    [string]$TargetPlatform = 'Unspecified',
    [string]$LineEndingPolicy = 'Unspecified',
    [string]$Format = 'Text'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$scriptDirectory = Split-Path -Parent $PSCommandPath
. (Join-Path $scriptDirectory 'probe-host.ps1')
. (Join-Path $scriptDirectory 'check-dependencies.ps1')
. (Join-Path $scriptDirectory 'check-project-readiness.ps1')
. (Join-Path $scriptDirectory 'validate-diagnostic-protocol.ps1')

function Get-MakerGuardCanonicalValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Value,
        [Parameter(Mandatory)][string[]]$AllowedValues
    )

    foreach ($allowedValue in $AllowedValues) {
        if ($allowedValue.Equals($Value, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $allowedValue
        }
    }
    return $null
}

function Write-MakerGuardPreflightInvocationError {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Code,
        [Parameter(Mandatory)][ValidateSet('Text', 'Json')][string]$OutputFormat
    )

    $messages = @{
        PREFLIGHT_FORMAT_UNSUPPORTED = 'Format 必须是 Text 或 Json。'
        PREFLIGHT_PROJECT_TYPE_UNSUPPORTED = 'ProjectType 必须是 Unspecified、Generic、NodeNpm、PowerShell 或 NodeNpmPowerShell。'
        PREFLIGHT_TARGET_PLATFORM_UNSUPPORTED = 'TargetPlatform 必须是 Unspecified、Windows 或 CrossPlatform。'
        PREFLIGHT_LINE_ENDING_POLICY_UNSUPPORTED = 'LineEndingPolicy 必须是 Unspecified、LF 或 CRLF。'
        PROJECT_PATH_NOT_FILESYSTEM = 'ProjectPath 必须是本地文件系统目录。'
        PROJECT_PATH_REMOTE_UNSUPPORTED = '预检只允许读取本地目录，不检查 UNC 或映射网络目录。'
        PROJECT_PATH_REPARSE_REFUSED = '项目路径链中包含符号链接或 junction，预检已停止。'
        PROJECT_PATH_NOT_DIRECTORY = 'ProjectPath 不是目录。'
        PROJECT_PATH_UNAVAILABLE = 'ProjectPath 不存在或无法只读访问。'
        PREFLIGHT_REPORT_TOO_LARGE = '预检报告超过 256 KiB 输出预算。'
        PREFLIGHT_INTERNAL_ERROR = '预检器内部失败，未修改项目。'
    }
    $selectedCode = $Code
    $errorObject = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        preflightVersion = 'V1.8-B1-R0'
        ok = $false
        errorCode = $selectedCode
    }
    try {
        [void](Assert-MakerGuardProtocolObject -Surface PREFLIGHT_INVOCATION_ERROR `
            -InputObject $errorObject)
    }
    catch {
        $selectedCode = 'PREFLIGHT_INTERNAL_ERROR'
        $errorObject = [pscustomobject][ordered]@{
            schemaVersion = '1.0.0'
            preflightVersion = 'V1.8-B1-R0'
            ok = $false
            errorCode = $selectedCode
        }
        try {
            [void](Assert-MakerGuardProtocolObject -Surface PREFLIGHT_INVOCATION_ERROR `
                -InputObject $errorObject)
        }
        catch {
            # The fixed INTERNAL_ERROR remains the only safe fallback if protocol assets are unavailable.
        }
    }

    if ($OutputFormat -eq 'Json') {
        $errorObject | ConvertTo-Json -Depth 4
        return
    }
    Write-Output ('MakerGuard 无法完成开工前预检：{0}' -f $messages[$selectedCode])
    Write-Output ('错误代码：{0}' -f $selectedCode)
}

function Test-MakerGuardPreflightRemotePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CandidatePath)

    if ($CandidatePath -match '^[\\/]{2}') {
        return $true
    }
    $driveMatch = [regex]::Match($CandidatePath, '^([A-Za-z]):')
    $driveName = if ($driveMatch.Success) {
        $driveMatch.Groups[1].Value
    }
    elseif (-not [System.IO.Path]::IsPathFullyQualified($CandidatePath)) {
        (Get-Location).Drive.Name
    }
    else {
        $null
    }
    if ([string]::IsNullOrWhiteSpace($driveName)) {
        return $false
    }
    $drive = Get-PSDrive -Name $driveName -ErrorAction SilentlyContinue
    if ($null -eq $drive) {
        return $false
    }
    return (
        -not [string]::IsNullOrWhiteSpace([string]$drive.DisplayRoot) -and
        [string]$drive.DisplayRoot -match '^[\\/]{2}'
    )
}

function Test-MakerGuardPreflightNonFileSystemPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CandidatePath)

    $providerMatch = [regex]::Match($CandidatePath, '^([^:]+)::')
    if ($providerMatch.Success) {
        return $providerMatch.Groups[1].Value -ne 'Microsoft.PowerShell.Core\FileSystem'
    }
    $driveMatch = [regex]::Match($CandidatePath, '^([^\\/:]+):')
    if (-not $driveMatch.Success) {
        return $false
    }
    $drive = Get-PSDrive -Name $driveMatch.Groups[1].Value -ErrorAction SilentlyContinue
    return ($null -ne $drive -and $drive.Provider.Name -ne 'FileSystem')
}

function Test-MakerGuardPreflightPathHasReparsePoint {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CandidatePath)

    $filesystemPrefix = 'Microsoft.PowerShell.Core\FileSystem::'
    $pathForCheck = if ($CandidatePath.StartsWith(
        $filesystemPrefix,
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        $CandidatePath.Substring($filesystemPrefix.Length)
    }
    else {
        $CandidatePath
    }
    $fullPath = [System.IO.Path]::GetFullPath($pathForCheck)
    $pathRoot = [System.IO.Path]::GetPathRoot($fullPath)
    $relativePath = [System.IO.Path]::GetRelativePath($pathRoot, $fullPath)
    if ($relativePath -eq '.') {
        return $false
    }

    $currentPath = $pathRoot
    foreach ($segment in $relativePath -split '[\\/]') {
        if ([string]::IsNullOrWhiteSpace($segment)) {
            continue
        }
        $currentPath = Join-Path $currentPath $segment
        $item = Get-Item -LiteralPath $currentPath -Force -ErrorAction Stop
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            return $true
        }
    }
    return $false
}

function Get-MakerGuardPreflightTextLines {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Report)

    $readinessText = @{
        READY = '可以开始开发'
        ACTIONS_REQUIRED = '需要先完成准备动作'
        DECISIONS_REQUIRED = '需要先补齐项目决策'
        BLOCKED = '存在阻断问题'
    }
    $actionText = @{
        DECIDE_PROJECT_TYPE = '确定项目类型。'
        DECIDE_TARGET_PLATFORM = '确定目标平台是 Windows 还是跨平台。'
        DECIDE_LINE_ENDING_POLICY = '确定统一使用 LF 还是 CRLF。'
        USE_WINDOWS_HOST = '改用受支持的 Windows 主机。'
        USE_POWERSHELL_7 = '使用 PowerShell 7 或更高版本。'
        INSTALL_OR_REPAIR_GIT = '安装或修复 Git，并核对命令来源。'
        VERIFY_GIT_COMMAND_RESOLUTION = '消除 Git 的多路径或项目内遮蔽。'
        INSTALL_OR_REPAIR_NODE = '安装或修复 Node.js，并核对命令来源。'
        VERIFY_NODE_COMMAND_RESOLUTION = '消除 Node.js 的多路径或项目内遮蔽。'
        INSTALL_OR_REPAIR_NPM = '修复 npm 安装，并核对 npm.cmd 来源。'
        VERIFY_NPM_COMMAND_RESOLUTION = '消除 npm 的多路径或项目内遮蔽。'
        CREATE_EDITORCONFIG = '创建根级 .editorconfig。'
        REVIEW_EDITORCONFIG = '人工检查不安全或不可读取的 .editorconfig。'
        UPDATE_EDITORCONFIG = '补齐 .editorconfig 的 UTF-8、换行和末尾换行规则。'
        CREATE_GITATTRIBUTES = '创建根级 .gitattributes。'
        REVIEW_GITATTRIBUTES = '人工检查不安全或不可读取的 .gitattributes。'
        UPDATE_GITATTRIBUTES = '补齐 .gitattributes 的统一换行基线。'
        CREATE_PACKAGE_JSON = '创建 npm 项目的 package.json。'
        REPAIR_PACKAGE_JSON = '修复 package.json 的 UTF-8、JSON 或依赖声明。'
        SELECT_SUPPORTED_NODE_PROFILE = '当前仅支持 npm；请确认包管理器或等待对应预检能力。'
        DECLARE_NPM_PACKAGE_MANAGER = '在 package.json 中明确并对齐 npm 版本。'
        RESOLVE_LOCKFILE_CONFLICT = '确认唯一包管理器并处理冲突 lockfile。'
        GENERATE_NPM_LOCKFILE = '在后续获批步骤中生成 npm lockfile。'
        REPAIR_NPM_LOCKFILE = '核对并修复 package.json 与 npm lockfile 的基线。'
        DECLARE_NODE_ENGINE = '建议在 package.json 中声明 engines.node。'
        ALIGN_NODE_VERSION = '切换到项目声明且已验证的 Node.js 版本。'
        INSTALL_NPM_DEPENDENCIES = '在后续获批步骤中按 lockfile 安装依赖。'
        REPAIR_NODE_MODULES = '按确认的 npm 基线恢复不完整的 node_modules。'
        REVIEW_DEPENDENCY_VERSION_RANGES = '人工核对预检无法确定性验证的依赖范围。'
        USE_POWERSHELL_SAFE_ARGV = '开发 PowerShell 脚本时使用参数数组、调用运算符和 splatting。'
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add('MakerGuard V1.8 开工前只读预检')
    [void]$lines.Add(('结论：{0}（{1}）' -f $readinessText[$Report.readiness], $Report.readiness))
    [void]$lines.Add(('处置：{0}' -f $Report.overallDisposition))
    [void]$lines.Add(('项目类型：{0}；目标平台：{1}；换行策略：{2}' -f
        $Report.inputs.projectType,
        $Report.inputs.targetPlatform,
        $Report.inputs.lineEndingPolicy
    ))
    [void]$lines.Add(('检查统计：通过 {0}，待动作 {1}，待决策 {2}，阻断 {3}。' -f
        $Report.summary.passCount,
        $Report.summary.actionRequiredCount,
        $Report.summary.decisionRequiredCount,
        $Report.summary.blockedCount
    ))
    [void]$lines.Add('')
    [void]$lines.Add('准备清单：')
    if ($Report.preparationPlan.Count -eq 0) {
        [void]$lines.Add('- 没有必须的准备动作。')
    }
    else {
        foreach ($action in $Report.preparationPlan) {
            $requirement = if ($action.requirement -eq 'REQUIRED') { '必须' } else { '建议' }
            [void]$lines.Add(('- {0}. [{1}] {2}（{3}）' -f
                $action.sequence,
                $requirement,
                $actionText[$action.actionId],
                $action.reasonCode
            ))
        }
    }
    [void]$lines.Add('')
    [void]$lines.Add('边界：本次没有联网、安装依赖、运行项目代码或修改项目文件。')
    [void]$lines.Add('说明：只检查根级编码/换行基线；具体文件仍需开发后的 D2/D3 诊断。')
    return @($lines)
}

$canonicalFormat = Get-MakerGuardCanonicalValue -Value $Format -AllowedValues @('Text', 'Json')
if ($null -eq $canonicalFormat) {
    Write-MakerGuardPreflightInvocationError -Code 'PREFLIGHT_FORMAT_UNSUPPORTED' -OutputFormat 'Text'
    exit 2
}
$Format = $canonicalFormat

$canonicalProjectType = Get-MakerGuardCanonicalValue -Value $ProjectType -AllowedValues @(
    'Unspecified', 'Generic', 'NodeNpm', 'PowerShell', 'NodeNpmPowerShell'
)
if ($null -eq $canonicalProjectType) {
    Write-MakerGuardPreflightInvocationError -Code 'PREFLIGHT_PROJECT_TYPE_UNSUPPORTED' -OutputFormat $Format
    exit 2
}
$ProjectType = $canonicalProjectType

$canonicalTargetPlatform = Get-MakerGuardCanonicalValue -Value $TargetPlatform -AllowedValues @(
    'Unspecified', 'Windows', 'CrossPlatform'
)
if ($null -eq $canonicalTargetPlatform) {
    Write-MakerGuardPreflightInvocationError -Code 'PREFLIGHT_TARGET_PLATFORM_UNSUPPORTED' -OutputFormat $Format
    exit 2
}
$TargetPlatform = $canonicalTargetPlatform

$canonicalLineEndingPolicy = Get-MakerGuardCanonicalValue -Value $LineEndingPolicy -AllowedValues @(
    'Unspecified', 'LF', 'CRLF'
)
if ($null -eq $canonicalLineEndingPolicy) {
    Write-MakerGuardPreflightInvocationError -Code 'PREFLIGHT_LINE_ENDING_POLICY_UNSUPPORTED' -OutputFormat $Format
    exit 2
}
$LineEndingPolicy = $canonicalLineEndingPolicy

if (Test-MakerGuardPreflightNonFileSystemPath -CandidatePath $ProjectPath) {
    Write-MakerGuardPreflightInvocationError -Code 'PROJECT_PATH_NOT_FILESYSTEM' -OutputFormat $Format
    exit 2
}
if (Test-MakerGuardPreflightRemotePath -CandidatePath $ProjectPath) {
    Write-MakerGuardPreflightInvocationError -Code 'PROJECT_PATH_REMOTE_UNSUPPORTED' -OutputFormat $Format
    exit 2
}

try {
    if (Test-MakerGuardPreflightPathHasReparsePoint -CandidatePath $ProjectPath) {
        Write-MakerGuardPreflightInvocationError -Code 'PROJECT_PATH_REPARSE_REFUSED' -OutputFormat $Format
        exit 2
    }
    $projectItem = Get-Item -LiteralPath $ProjectPath -Force -ErrorAction Stop
    if (-not $projectItem.PSIsContainer) {
        Write-MakerGuardPreflightInvocationError -Code 'PROJECT_PATH_NOT_DIRECTORY' -OutputFormat $Format
        exit 2
    }
    if ($projectItem.PSProvider.Name -ne 'FileSystem') {
        Write-MakerGuardPreflightInvocationError -Code 'PROJECT_PATH_NOT_FILESYSTEM' -OutputFormat $Format
        exit 2
    }
    $resolvedProjectPath = (Resolve-Path -LiteralPath $ProjectPath -ErrorAction Stop).Path
}
catch {
    Write-MakerGuardPreflightInvocationError -Code 'PROJECT_PATH_UNAVAILABLE' -OutputFormat $Format
    exit 2
}

try {
    $reportParameters = @{
        ProjectRoot = $resolvedProjectPath
        ProjectType = $ProjectType
        TargetPlatform = $TargetPlatform
        LineEndingPolicy = $LineEndingPolicy
    }
    $report = Get-MakerGuardProjectReadiness @reportParameters
    [void](Assert-MakerGuardProtocolObject -Surface PREFLIGHT_REPORT -InputObject $report)
    $json = $report | ConvertTo-Json -Depth 30

    $outputText = if ($Format -eq 'Json') {
        $json
    }
    else {
        @(Get-MakerGuardPreflightTextLines -Report $report) -join [Environment]::NewLine
    }
    $outputByteCount = [System.Text.Encoding]::UTF8.GetByteCount($outputText)
    if ($outputByteCount -gt 262144) {
        Write-MakerGuardPreflightInvocationError -Code 'PREFLIGHT_REPORT_TOO_LARGE' -OutputFormat $Format
        exit 2
    }

    Write-Output $outputText
    if ($report.readiness -eq 'READY') {
        exit 0
    }
    exit 1
}
catch {
    Write-MakerGuardPreflightInvocationError -Code 'PREFLIGHT_INTERNAL_ERROR' -OutputFormat $Format
    exit 2
}
