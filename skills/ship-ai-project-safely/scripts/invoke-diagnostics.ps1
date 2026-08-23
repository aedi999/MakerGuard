[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProjectPath,
    [string]$Format = 'Text'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$initialDiagnosticTextEnvironment = [pscustomobject][ordered]@{
    initialConsoleInputEncoding = $(try { [string][Console]::InputEncoding.WebName } catch { 'unknown' })
    initialConsoleOutputEncoding = $(try { [string][Console]::OutputEncoding.WebName } catch { 'unknown' })
    initialNativeOutputEncoding = $(try { [string]$OutputEncoding.WebName } catch { 'unknown' })
    culture = $(if ([string]::IsNullOrWhiteSpace([string][Globalization.CultureInfo]::CurrentCulture.Name)) {
        'invariant'
    } else {
        [string][Globalization.CultureInfo]::CurrentCulture.Name
    })
    uiCulture = $(if ([string]::IsNullOrWhiteSpace([string][Globalization.CultureInfo]::CurrentUICulture.Name)) {
        'invariant'
    } else {
        [string][Globalization.CultureInfo]::CurrentUICulture.Name
    })
}
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$scriptDirectory = Split-Path -Parent $PSCommandPath
. (Join-Path $scriptDirectory 'probe-host.ps1')
. (Join-Path $scriptDirectory 'check-dependencies.ps1')
. (Join-Path $scriptDirectory 'check-encoding.ps1')
. (Join-Path $scriptDirectory 'check-powershell-semantics.ps1')
. (Join-Path $scriptDirectory 'validate-diagnostic-protocol.ps1')

function ConvertTo-MakerGuardDeveloperDisplayPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [ValidateRange(1, 32767)][int]$MaxCharacters = 4096
    )

    $normalizedPath = $RelativePath.Replace('\', '/')
    if (
        [System.IO.Path]::IsPathFullyQualified($normalizedPath) -or
        $normalizedPath -eq '..' -or
        $normalizedPath.StartsWith('../', [System.StringComparison]::Ordinal) -or
        $normalizedPath.StartsWith('/', [System.StringComparison]::Ordinal) -or
        $normalizedPath -match '^[A-Za-z]:' -or
        '..' -in @($normalizedPath.Split('/'))
    ) {
        return $null
    }

    $builder = [System.Text.StringBuilder]::new()
    foreach ($character in $normalizedPath.ToCharArray()) {
        $category = [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($character)
        if ($category -in @(
            [System.Globalization.UnicodeCategory]::Control,
            [System.Globalization.UnicodeCategory]::Format,
            [System.Globalization.UnicodeCategory]::LineSeparator,
            [System.Globalization.UnicodeCategory]::ParagraphSeparator,
            [System.Globalization.UnicodeCategory]::Surrogate
        )) {
            [void]$builder.Append(('\u{0:X4}' -f [int]$character))
        }
        else {
            [void]$builder.Append($character)
        }
        if ($builder.Length -gt $MaxCharacters) {
            return $null
        }
    }
    return $builder.ToString()
}

function Add-MakerGuardBoundedTextLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$State,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Line,
        [Parameter(Mandatory)][ValidateRange(1, 2147483647)][int]$MaxBytes,
        [ValidateRange(0, 2147483647)][int]$ReservedBytes = 0
    )

    if ([bool]$State['truncated']) {
        return $false
    }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $lineBytes = $utf8.GetByteCount($Line + [Environment]::NewLine)
    if (([long]$State['bytes'] + $lineBytes + $ReservedBytes) -gt $MaxBytes) {
        $State['truncated'] = $true
        return $false
    }
    $lines = [System.Collections.Generic.List[string]]$State['lines']
    [void]$Lines.Add($Line)
    $State['bytes'] = [long]$State['bytes'] + $lineBytes
    return $true
}

function Get-MakerGuardTextReportLines {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Report,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$SortedFindings,
        [switch]$IncludeDeveloperDetails,
        [AllowNull()][System.Collections.IDictionary]$LocalPathByFileRef
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    $state = [ordered]@{ lines = $lines; bytes = [long]0; truncated = $false }
    $maxTextBytes = if ($IncludeDeveloperDetails) { 1MB } else { [int]::MaxValue }
    $truncationLine = '[WARNING] 本地开发者报告达到 1 MiB 输出上限；其余定位条目未显示。'
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $reservedBytes = if ($IncludeDeveloperDetails) {
        $utf8.GetByteCount($truncationLine + [Environment]::NewLine)
    }
    else {
        0
    }
    $appendLine = {
        param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)
        [void](Add-MakerGuardBoundedTextLine -State $state -Line $Line `
            -MaxBytes $maxTextBytes -ReservedBytes $reservedBytes)
    }

    if ($IncludeDeveloperDetails) {
        [void]$appendLine.Invoke('警告：这是本地开发者报告，包含项目相对路径，请勿直接外发。')
        [void]$appendLine.Invoke('路径边界：只显示项目内相对路径，不显示项目绝对根目录，也不显示源码。')
        [void]$appendLine.Invoke('')
    }
    [void]$appendLine.Invoke('MakerGuard 环境与依赖诊断')
    [void]$appendLine.Invoke(('模式：只读    诊断版本：{0}' -f $Report.diagnosticVersion))
    [void]$appendLine.Invoke(('项目指纹：{0}    项目类型：{1}' -f `
        $Report.project.pathFingerprint.Substring(0, 12), $Report.project.projectType))
    [void]$appendLine.Invoke(('结论：{0} 个错误，{1} 个警告，{2} 条提示。' -f `
        $Report.summary.errorCount, $Report.summary.warningCount, $Report.summary.infoCount))
    [void]$appendLine.Invoke('')
    [void]$appendLine.Invoke('环境：')
    [void]$appendLine.Invoke(('- PowerShell {0} ({1})：{2}' -f `
        $Report.host.powershell.version,
        $Report.host.powershell.edition,
        $(if ($Report.host.powershell.supported) { '可用' } else { '不支持' })))
    foreach ($tool in $Report.host.tools) {
        $versionText = if ([string]::IsNullOrWhiteSpace([string]$tool.version)) {
            '版本未确认'
        }
        else {
            [string]$tool.version
        }
        $pathText = if ($null -eq $tool.selectedPath) { '未解析' } else { $tool.selectedPath }
        [void]$appendLine.Invoke(('- {0}：{1}，{2}，{3}' -f `
            $tool.name, $tool.status, $versionText, $pathText))
    }
    [void]$appendLine.Invoke('')
    [void]$appendLine.Invoke('依赖：')
    if (-not $Report.dependencies.applicable) {
        [void]$appendLine.Invoke('- 根目录没有 package.json，本次不做 Node 依赖检查。')
    }
    else {
        [void]$appendLine.Invoke(('- package.json：{0}' -f $Report.dependencies.packageJsonStatus))
        [void]$appendLine.Invoke(('- 包管理器：{0}；版本比对：{1}' -f `
            $Report.dependencies.effectivePackageManager,
            $Report.dependencies.packageManagerVersionComparison))
        [void]$appendLine.Invoke(('- lockfile：{0}（{1}）' -f `
            $Report.dependencies.lockfileStatus,
            ($Report.dependencies.detectedLockfiles -join ', ')))
        [void]$appendLine.Invoke(('- node_modules：{0}；声明 {1} 个直接依赖，检查了 {2} 个版本记录。' -f `
            $(if ($Report.dependencies.nodeModules.present) { '存在' } else { '不存在' }),
            $Report.dependencies.nodeModules.directDeclaredCount,
            $Report.dependencies.nodeModules.metadataCheckedCount))
    }
    [void]$appendLine.Invoke('')
    [void]$appendLine.Invoke('文件编码：')
    [void]$appendLine.Invoke(('- 扫描状态：{0}；分析 {1} 个安全文本候选，共 {2} 字节。' -f `
        $Report.fileAnalysis.status,
        $Report.fileAnalysis.analyzedFileCount,
        $Report.fileAnalysis.totalBytes))
    [void]$appendLine.Invoke(('- UTF-8/ASCII：{0}；非 UTF-8：{1}；无法识别：{2}。' -f `
        ($Report.fileAnalysis.encodingCounts.ASCII +
            $Report.fileAnalysis.encodingCounts.UTF8_NO_BOM +
            $Report.fileAnalysis.encodingCounts.UTF8_BOM),
        ($Report.fileAnalysis.encodingCounts.UTF16LE_BOM +
            $Report.fileAnalysis.encodingCounts.UTF16BE_BOM +
            $Report.fileAnalysis.encodingCounts.UTF32LE_BOM +
            $Report.fileAnalysis.encodingCounts.UTF32BE_BOM +
            $Report.fileAnalysis.encodingCounts.UTF16LE_NO_BOM +
            $Report.fileAnalysis.encodingCounts.UTF16BE_NO_BOM +
            $Report.fileAnalysis.encodingCounts.GBK_COMPATIBLE),
        $Report.fileAnalysis.encodingCounts.UNKNOWN_OR_BINARY))
    [void]$appendLine.Invoke(('- 换行：LF {0}，CRLF {1}，混合 {2}，单独 CR {3}；匿名问题文件 {4} 个。' -f `
        $Report.fileAnalysis.lineEndingCounts.LF,
        $Report.fileAnalysis.lineEndingCounts.CRLF,
        $Report.fileAnalysis.lineEndingCounts.MIXED,
        $Report.fileAnalysis.lineEndingCounts.CR,
        $Report.fileAnalysis.issueFileCount))
    [void]$appendLine.Invoke(('- 含非 ASCII 路径的已分析文件：{0}；敏感文件跳过：{1}；重解析点跳过：{2}。' -f `
        $Report.fileAnalysis.nonAsciiPathCount,
        $Report.fileAnalysis.sensitiveFileSkippedCount,
        $Report.fileAnalysis.reparsePointSkippedCount))
    [void]$appendLine.Invoke('')
    [void]$appendLine.Invoke('PowerShell 引号与参数：')
    [void]$appendLine.Invoke(('- AST 状态：{0}；候选 {1} 个，成功解析 {2} 个，语法错误文件 {3} 个。' -f `
        $Report.shellAnalysis.status,
        $Report.shellAnalysis.candidateFileCount,
        $Report.shellAnalysis.parsedFileCount,
        $Report.shellAnalysis.parseErrorFileCount))
    [void]$appendLine.Invoke(('- 调用：& 运算符 {0} 次，参数 splatting {1} 次，Start-Process {2} 次，嵌套 shell {3} 次。' -f `
        $Report.shellAnalysis.invocationCounts.callOperator,
        $Report.shellAnalysis.invocationCounts.splattedArgument,
        $Report.shellAnalysis.invocationCounts.startProcess,
        $Report.shellAnalysis.invocationCounts.nestedShell))
    $issueSummaryLabel = if ($IncludeDeveloperDetails) { '本地可定位问题' } else { '匿名问题' }
    [void]$appendLine.Invoke(('- {0}：{1} 条，涉及 {2} 个文件；覆盖范围仅限高置信静态规则。' -f `
        $issueSummaryLabel,
        $Report.shellAnalysis.issueCount,
        $Report.shellAnalysis.issueFileCount))

    if ($IncludeDeveloperDetails) {
        [void]$appendLine.Invoke('')
        [void]$appendLine.Invoke('PowerShell 本地定位：')
        if ($Report.shellAnalysis.issuesIncludedCount -eq 0) {
            [void]$appendLine.Invoke('- 没有需要本地定位的 D3 问题。')
        }
        else {
            $developerIssueViews = @(
                foreach ($issue in @($Report.shellAnalysis.issues)) {
                    $relativePath = if (
                        $null -ne $LocalPathByFileRef -and
                        $LocalPathByFileRef.Contains([string]$issue.fileRef)
                    ) {
                        [string]$LocalPathByFileRef[[string]$issue.fileRef]
                    }
                    else {
                        $null
                    }
                    $displayPath = if ($null -ne $relativePath) {
                        ConvertTo-MakerGuardDeveloperDisplayPath -RelativePath $relativePath
                    }
                    else {
                        $null
                    }
                    if ([string]::IsNullOrWhiteSpace($displayPath)) {
                        $displayPath = '匿名文件-{0}' -f ([string]$issue.fileRef).Substring(0, 12)
                    }
                    [pscustomobject]@{
                        displayPath = $displayPath
                        issue = $issue
                    }
                }
            ) | Sort-Object displayPath, @{ Expression = { $_.issue.line } }, `
                @{ Expression = { $_.issue.column } }, @{ Expression = { $_.issue.code } }

            foreach ($view in $developerIssueViews) {
                $issue = $view.issue
                $definition = Get-MakerGuardShellFindingDefinition -Code $issue.code
                [void]$appendLine.Invoke(('[{0}] {1}:{2}:{3}' -f `
                    $issue.severity, $view.displayPath, $issue.line, $issue.column))
                [void]$appendLine.Invoke(('  规则：{0}' -f $issue.code))
                [void]$appendLine.Invoke(('  问题：{0}' -f $definition.Title))
                [void]$appendLine.Invoke(('  原因：{0}' -f $definition.Explanation))
                [void]$appendLine.Invoke(('  建议：{0}' -f $definition.SafeAction))
                [void]$appendLine.Invoke('')
                if ([bool]$state['truncated']) {
                    break
                }
            }
        }
    }

    [void]$appendLine.Invoke('')
    [void]$appendLine.Invoke('发现：')
    if ($SortedFindings.Count -eq 0) {
        [void]$appendLine.Invoke('- 本小块未发现环境、直接依赖、编码、换行或 PowerShell 参数问题。')
    }
    else {
        foreach ($finding in $SortedFindings) {
            [void]$appendLine.Invoke(('- [{0}] {1}（{2}）' -f `
                $finding.severity, $finding.title, $finding.code))
            [void]$appendLine.Invoke(('  {0}' -f $finding.explanation))
            [void]$appendLine.Invoke(('  安全建议：{0}' -f $finding.safeAction))
        }
    }
    [void]$appendLine.Invoke('')
    [void]$appendLine.Invoke('安全记录：诊断器未请求联网、安装依赖、运行项目代码、读取敏感文件或写入项目；AST 解析不执行脚本，报告不含源码正文。')
    [void]$appendLine.Invoke('隔离说明：工具版本查询只继承非密密环境白名单，但仍属于可信本机模式，没有操作系统级沙箱。')

    if ([bool]$state['truncated']) {
        $truncationBytes = $utf8.GetByteCount($truncationLine + [Environment]::NewLine)
        if (([long]$state['bytes'] + $truncationBytes) -le $maxTextBytes) {
            [void]$lines.Add($truncationLine)
        }
    }
    return $lines.ToArray()
}

function Write-MakerGuardInvocationError {
    param(
        [Parameter(Mandatory)][string]$Code,
        [Parameter(Mandatory)][string]$OutputFormat
    )

    $messages = @{
        DIAGNOSTIC_FORMAT_UNSUPPORTED = 'Format 必须是 Text、Json 或 DeveloperText。'
        PROJECT_PATH_NOT_FILESYSTEM = 'ProjectPath 必须是本地文件系统目录。'
        PROJECT_PATH_REMOTE_UNSUPPORTED = '诊断只允许读取本地目录，不检查 UNC 或映射网络目录。'
        PROJECT_PATH_REPARSE_REFUSED = '项目路径链中包含符号链接或 junction，诊断已停止。'
        PROJECT_PATH_NOT_DIRECTORY = 'ProjectPath 不是目录。'
        PROJECT_PATH_UNAVAILABLE = 'ProjectPath 不存在或无法只读访问。'
        DIAGNOSTIC_INTERNAL_ERROR = '诊断器内部失败，未修改项目。'
    }
    $selectedCode = $Code
    $errorObject = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        diagnosticVersion = 'V1.7-B1-D3'
        ok = $false
        errorCode = $selectedCode
    }
    try {
        [void](Assert-MakerGuardProtocolObject -Surface DIAGNOSTIC_INVOCATION_ERROR `
            -InputObject $errorObject)
    }
    catch {
        $selectedCode = 'DIAGNOSTIC_INTERNAL_ERROR'
        $errorObject = [pscustomobject][ordered]@{
            schemaVersion = '1.0.0'
            diagnosticVersion = 'V1.7-B1-D3'
            ok = $false
            errorCode = $selectedCode
        }
        try {
            [void](Assert-MakerGuardProtocolObject -Surface DIAGNOSTIC_INVOCATION_ERROR `
                -InputObject $errorObject)
        }
        catch {
            # The fixed INTERNAL_ERROR remains the only safe fallback if protocol assets are unavailable.
        }
    }

    if ($OutputFormat -eq 'Json') {
        $errorObject | ConvertTo-Json -Depth 4
    }
    else {
        Write-Output ('MakerGuard 无法开始诊断：{0}' -f $messages[$selectedCode])
        Write-Output ('错误代码：{0}' -f $selectedCode)
    }
}

function Test-MakerGuardRemoteProjectPath {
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

function Test-MakerGuardNonFileSystemProjectPath {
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

function Test-MakerGuardProjectPathHasReparsePoint {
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

$canonicalFormat = @('Text', 'Json', 'DeveloperText') | Where-Object {
    $_.Equals($Format, [System.StringComparison]::OrdinalIgnoreCase)
} | Select-Object -First 1
if ($null -eq $canonicalFormat) {
    Write-MakerGuardInvocationError -Code 'DIAGNOSTIC_FORMAT_UNSUPPORTED' -OutputFormat 'Text'
    exit 2
}
$Format = $canonicalFormat

if (Test-MakerGuardNonFileSystemProjectPath -CandidatePath $ProjectPath) {
    Write-MakerGuardInvocationError -Code 'PROJECT_PATH_NOT_FILESYSTEM' -OutputFormat $Format
    exit 2
}

if (Test-MakerGuardRemoteProjectPath -CandidatePath $ProjectPath) {
    Write-MakerGuardInvocationError -Code 'PROJECT_PATH_REMOTE_UNSUPPORTED' -OutputFormat $Format
    exit 2
}

try {
    if (Test-MakerGuardProjectPathHasReparsePoint -CandidatePath $ProjectPath) {
        Write-MakerGuardInvocationError -Code 'PROJECT_PATH_REPARSE_REFUSED' -OutputFormat $Format
        exit 2
    }
    $projectItem = Get-Item -LiteralPath $ProjectPath -Force -ErrorAction Stop
    if (-not $projectItem.PSIsContainer) {
        Write-MakerGuardInvocationError -Code 'PROJECT_PATH_NOT_DIRECTORY' -OutputFormat $Format
        exit 2
    }
    if ($projectItem.PSProvider.Name -ne 'FileSystem') {
        Write-MakerGuardInvocationError -Code 'PROJECT_PATH_NOT_FILESYSTEM' -OutputFormat $Format
        exit 2
    }
    $resolvedProjectPath = (Resolve-Path -LiteralPath $ProjectPath -ErrorAction Stop).Path
}
catch {
    Write-MakerGuardInvocationError -Code 'PROJECT_PATH_UNAVAILABLE' -OutputFormat $Format
    exit 2
}

try {
    $normalizedProjectPath = Get-MakerGuardNormalizedDirectoryPath -Path $resolvedProjectPath
    $projectFingerprint = Get-MakerGuardSha256Text -Text $normalizedProjectPath.ToLowerInvariant()
    $projectPathKind = 'LOCAL_DIRECTORY'

    $hostResult = Get-MakerGuardHostProbe -ProjectRoot $normalizedProjectPath
    $dependencyResult = Get-MakerGuardNodeProjectProbe -ProjectRoot $normalizedProjectPath `
        -HostProbe $hostResult.host
    $encodingResult = Get-MakerGuardEncodingProbe -ProjectRoot $normalizedProjectPath `
        -DiagnosticTextEnvironment $initialDiagnosticTextEnvironment
    $shellResult = Get-MakerGuardPowerShellSemanticsProbe -ProjectRoot $normalizedProjectPath `
        -IncludeLocalPathMap:($Format -eq 'DeveloperText')

    $allFindings = [System.Collections.Generic.List[object]]::new()
    foreach ($finding in @($hostResult.findings)) {
        [void]$allFindings.Add($finding)
    }
    foreach ($finding in @($dependencyResult.findings)) {
        [void]$allFindings.Add($finding)
    }
    foreach ($finding in @($encodingResult.findings)) {
        [void]$allFindings.Add($finding)
    }
    foreach ($finding in @($shellResult.findings)) {
        [void]$allFindings.Add($finding)
    }

    $severityOrder = @{ ERROR = 0; WARNING = 1; INFO = 2 }
    $sortedFindings = @(
        $allFindings |
            Sort-Object @{ Expression = { $severityOrder[$_.severity] } }, code
    )
    $errorCount = @($sortedFindings | Where-Object severity -eq 'ERROR').Count
    $warningCount = @($sortedFindings | Where-Object severity -eq 'WARNING').Count
    $infoCount = @($sortedFindings | Where-Object severity -eq 'INFO').Count
    $resultCode = if ($errorCount -gt 0) {
        'ISSUES_FOUND'
    }
    elseif ($warningCount -gt 0) {
        'WARNINGS'
    }
    else {
        'PASS'
    }

    $report = [pscustomobject][ordered]@{
        schemaVersion = '1.2.1'
        diagnosticVersion = 'V1.7-B1-D3'
        generatedAt = [DateTimeOffset]::UtcNow.ToString('o')
        mode = 'READ_ONLY'
        resultCode = $resultCode
        project = [pscustomobject][ordered]@{
            pathKind = $projectPathKind
            pathFingerprint = $projectFingerprint
            containsNonAscii = [bool]($normalizedProjectPath -match '[^\x00-\x7F]')
            projectType = if ($dependencyResult.dependencies.applicable) { 'NODE' } else { 'UNKNOWN' }
        }
        host = $hostResult.host
        dependencies = $dependencyResult.dependencies
        fileAnalysis = $encodingResult.fileAnalysis
        shellAnalysis = $shellResult.shellAnalysis
        findings = $sortedFindings
        summary = [pscustomobject][ordered]@{
            errorCount = $errorCount
            warningCount = $warningCount
            infoCount = $infoCount
            overallDisposition = if ($errorCount -gt 0) { 'HOLD' } else { 'CONTINUE' }
        }
        safety = [pscustomobject][ordered]@{
            isolationMode = 'TRUSTED_LOCAL_NO_OS_SANDBOX'
            versionProcessEnvironment = 'ALLOWLISTED_NONSECRET'
            networkOperationRequested = $false
            dependencyInstallRequested = $false
            projectCodeExecutionRequested = $false
            sensitiveFileReadRequested = $false
            projectFileWriteRequested = $false
            fileContentEmitted = $false
        }
    }

    [void](Assert-MakerGuardProtocolObject -Surface DIAGNOSTIC_REPORT -InputObject $report)
    if ($Format -eq 'Json') {
        $report | ConvertTo-Json -Depth 20
    }
    else {
        $textLines = @(Get-MakerGuardTextReportLines -Report $report `
            -SortedFindings $sortedFindings `
            -IncludeDeveloperDetails:($Format -eq 'DeveloperText') `
            -LocalPathByFileRef $shellResult.localPathByFileRef)
        Write-Output $textLines
    }

    if ($errorCount -gt 0) {
        exit 1
    }
    exit 0
}
catch {
    Write-MakerGuardInvocationError -Code 'DIAGNOSTIC_INTERNAL_ERROR' -OutputFormat $Format
    exit 2
}
