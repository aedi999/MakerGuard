[CmdletBinding()]
param(
    [string]$SourceSurface = '',
    [string]$Code = '',
    [string]$Format = 'Text'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$scriptDirectory = Split-Path -Parent $PSCommandPath
. (Join-Path $scriptDirectory 'validate-resolution-catalog.ps1')

function Get-MakerGuardResolutionCanonicalValue {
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

function Write-MakerGuardResolutionError {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ErrorCode,
        [Parameter(Mandatory)][string]$OutputFormat
    )

    $messages = @{
        RESOLUTION_CATALOG_INVALID = '处置知识库未通过完整性门禁，查询已经停止。'
        RESOLUTION_CODE_INVALID = 'Code 必须是登记格式的全大写代码。'
        RESOLUTION_CODE_UNKNOWN = '指定来源中不存在这个代码。'
        RESOLUTION_FORMAT_UNSUPPORTED = 'Format 必须是 Text 或 Json。'
        RESOLUTION_INTERNAL_ERROR = '查询器内部失败，没有执行任何处理动作。'
        RESOLUTION_REPORT_TOO_LARGE = '查询结果超过 256 KiB 输出预算。'
        RESOLUTION_SOURCE_SURFACE_UNSUPPORTED = 'SourceSurface 不是受支持的代码来源。'
    }
    $selectedCode = if ($messages.ContainsKey($ErrorCode)) {
        $ErrorCode
    }
    else {
        'RESOLUTION_INTERNAL_ERROR'
    }
    $errorObject = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        catalogVersion = 'V1.9-B1-C0b'
        executionAvailability = 'NOT_IMPLEMENTED'
        ok = $false
        errorCode = $selectedCode
        notices = @('NO_EXECUTION')
    }

    try {
        $schemaPath = Join-Path $script:MakerGuardResolutionAssetsDirectory `
            'resolution-guidance-report.schema.json'
        $schemaAsset = Get-MakerGuardResolutionJsonAsset -Path $schemaPath -MaxBytes 262144
        $errorJson = $errorObject | ConvertTo-Json -Depth 10 -Compress
        $schemaValid = Test-Json -Json $errorJson -SchemaFile $schemaAsset.path -ErrorAction Stop
        if (-not $schemaValid) {
            throw 'RESOLUTION_REPORT_INVALID'
        }
    }
    catch {
        $selectedCode = 'RESOLUTION_INTERNAL_ERROR'
        $errorObject = [pscustomobject][ordered]@{
            schemaVersion = '1.0.0'
            catalogVersion = 'V1.9-B1-C0b'
            executionAvailability = 'NOT_IMPLEMENTED'
            ok = $false
            errorCode = $selectedCode
            notices = @('NO_EXECUTION')
        }
    }

    if ($OutputFormat -eq 'Json') {
        Write-Output ($errorObject | ConvertTo-Json -Depth 10)
        return
    }
    Write-Output ('MakerGuard 无法完成处置查询：{0}' -f $messages[$selectedCode])
    Write-Output ('错误代码：{0}' -f $selectedCode)
    Write-Output '边界：没有读取目标项目，也没有执行、下载、安装或修改任何内容。'
}

function Get-MakerGuardResolutionContextDescription {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$EmissionContext)

    switch ($EmissionContext.kind) {
        'PREFLIGHT_CHECK' {
            return '预检项 {0}，报告状态 {1}，类别 {2}' -f
                $EmissionContext.checkId,
                $EmissionContext.reportStatus,
                $EmissionContext.category
        }
        'PREFLIGHT_ACTION' {
            return '预检动作 {0}，要求 {1}，产物类别 {2}' -f
                $EmissionContext.actionId,
                $EmissionContext.requirement,
                $EmissionContext.artifact
        }
        'DIAGNOSTIC' {
            return '诊断类别 {0}，严重度 {1}，问题类型 {2}' -f
                $EmissionContext.category,
                $EmissionContext.severity,
                $EmissionContext.issueKind
        }
        'INVOCATION_ERROR' {
            return '调用错误场景，来源 {0}' -f $EmissionContext.sourceSurface
        }
        default {
            throw 'RESOLUTION_INTERNAL_ERROR'
        }
    }
}

function Get-MakerGuardResolutionTextLines {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Report)

    $requirementText = @{
        NONE = '无需处理'
        OPTIONAL = '可选处理'
        REQUIRED = '必须处理'
    }
    $handlingText = @{
        USER_DECISION_REQUIRED = '必须由开发者决定'
        MANUAL_REQUIRED = '必须人工处理'
        AUTOMATION_CANDIDATE = '未来自动化候选，目前不会执行'
        UNSUPPORTED = '当前不支持自动处理'
    }
    $treatmentById = @{}
    foreach ($treatment in @($Report.treatments)) {
        $treatmentById[[string]$treatment.treatmentId] = $treatment
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add('MakerGuard V1.9 只读处置查询')
    [void]$lines.Add(('代码：{0} / {1}' -f $Report.query.sourceSurface, $Report.query.code))
    [void]$lines.Add(('问题：{0}' -f $Report.codeExplanation.problemSummary))
    [void]$lines.Add(('原因：{0}' -f $Report.codeExplanation.whyThisHappens))
    [void]$lines.Add('')
    if ($Report.selectionStatus -eq 'CONTEXT_REQUIRED') {
        [void]$lines.Add('场景选择：这个代码有多个合法含义，必须先结合真实报告确定场景，不能合并成一个结论。')
    }
    else {
        [void]$lines.Add('场景选择：这个代码当前只有一个登记场景。')
    }
    [void]$lines.Add('重要说明：本次没有读取项目，不能替你选择场景，也没有执行任何修复。')
    [void]$lines.Add('')

    $contextNumber = 0
    foreach ($binding in @($Report.contexts)) {
        $contextNumber++
        [void]$lines.Add(('场景 {0}' -f $contextNumber))
        [void]$lines.Add(('场景编号：{0}' -f $binding.contextId))
        [void]$lines.Add(('含义：{0}' -f (
            Get-MakerGuardResolutionContextDescription -EmissionContext $binding.emissionContext
        )))
        [void]$lines.Add(('处理要求：{0}（{1}）' -f
            $requirementText[$binding.effectiveRequirement],
            $binding.effectiveRequirement
        ))
        if ($binding.effectiveRequirement -eq 'NONE') {
            [void]$lines.Add(('说明：{0}' -f $binding.noActionReason))
        }
        else {
            foreach ($treatmentId in @($binding.treatmentIds)) {
                $treatment = $treatmentById[[string]$treatmentId]
                [void]$lines.Add(('方案：{0}' -f $treatment.title))
                [void]$lines.Add(('方式：{0}（{1}）' -f
                    $handlingText[$treatment.handlingMode],
                    $treatment.handlingMode
                ))
                [void]$lines.Add(('目标：{0}' -f $treatment.developerOutcome))
                $stepNumber = 0
                foreach ($step in @($treatment.steps)) {
                    $stepNumber++
                    [void]$lines.Add(('  {0}. {1}' -f $stepNumber, $step.explanation))
                }
                if ($treatment.versionPolicy.mode -eq 'EVIDENCE_BOUND') {
                    [void]$lines.Add('版本规则：只按项目声明、lockfile、已安装元数据和已选配置核对；证据冲突或跨主版本时停止并让用户决定。')
                    [void]$lines.Add('版本边界：不会自动升级、降级，也不会把未核验版本当作答案。')
                }
                if ($treatment.PSObject.Properties.Name -contains 'manualReason') {
                    [void]$lines.Add(('人工原因：{0}' -f $treatment.manualReason))
                }
            }
        }
        [void]$lines.Add('')
    }

    if (@($Report.actions).Count -gt 0) {
        [void]$lines.Add('公开动作解释：')
        foreach ($action in @($Report.actions)) {
            [void]$lines.Add(('- {0}：{1}' -f $action.actionId, $action.plainLanguage))
        }
        [void]$lines.Add('')
    }
    [void]$lines.Add('边界：executionAvailability=NOT_IMPLEMENTED；本查询只解释，不执行命令、下载、安装、补丁或系统设置。')
    return @($lines)
}

$canonicalFormat = Get-MakerGuardResolutionCanonicalValue -Value $Format -AllowedValues @('Text', 'Json')
if ($null -eq $canonicalFormat) {
    Write-MakerGuardResolutionError -ErrorCode 'RESOLUTION_FORMAT_UNSUPPORTED' -OutputFormat 'Text'
    exit 2
}
$Format = $canonicalFormat

$canonicalSourceSurface = Get-MakerGuardResolutionCanonicalValue `
    -Value $SourceSurface `
    -AllowedValues @(
        'PREFLIGHT_REASON',
        'DIAGNOSTIC_CODE',
        'PREFLIGHT_INVOCATION_ERROR',
        'DIAGNOSTIC_INVOCATION_ERROR'
    )
if ($null -eq $canonicalSourceSurface) {
    Write-MakerGuardResolutionError `
        -ErrorCode 'RESOLUTION_SOURCE_SURFACE_UNSUPPORTED' `
        -OutputFormat $Format
    exit 2
}
$SourceSurface = $canonicalSourceSurface

if ($Code -cnotmatch '^[A-Z][A-Z0-9_.]{2,95}$') {
    Write-MakerGuardResolutionError -ErrorCode 'RESOLUTION_CODE_INVALID' -OutputFormat $Format
    exit 2
}

try {
    $context = Get-MakerGuardResolutionContext
}
catch {
    Write-MakerGuardResolutionError -ErrorCode 'RESOLUTION_CATALOG_INVALID' -OutputFormat $Format
    exit 2
}

$codeKey = Get-MakerGuardResolutionCodeKey -SourceSurface $SourceSurface -Code $Code
if (-not $context.codeExplanationByKey.ContainsKey($codeKey)) {
    Write-MakerGuardResolutionError -ErrorCode 'RESOLUTION_CODE_UNKNOWN' -OutputFormat $Format
    exit 2
}

try {
    $bindings = @(
        @($context.catalog.contextBindings) |
            Where-Object {
                $_.emissionContext.sourceSurface -ceq $SourceSurface -and
                $_.emissionContext.code -ceq $Code
            } |
            Sort-Object contextId
    )
    if ($bindings.Count -lt 1) {
        throw 'RESOLUTION_INTERNAL_ERROR'
    }

    $treatmentIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($binding in $bindings) {
        if ($binding.PSObject.Properties.Name -contains 'treatmentIds') {
            foreach ($treatmentId in @($binding.treatmentIds)) {
                [void]$treatmentIds.Add([string]$treatmentId)
            }
        }
    }
    $treatments = @(
        @($context.catalog.treatmentDefinitions) |
            Where-Object { $treatmentIds.Contains([string]$_.treatmentId) } |
            Sort-Object treatmentId
    )
    $actionIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($treatment in $treatments) {
        if ($treatment.appliesTo.kind -eq 'ACTION') {
            [void]$actionIds.Add([string]$treatment.appliesTo.actionId)
        }
    }
    $actions = @(
        @($context.catalog.actionExplanations) |
            Where-Object { $actionIds.Contains([string]$_.actionId) } |
            Sort-Object actionId
    )

    $report = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        catalogVersion = 'V1.9-B1-C0b'
        executionAvailability = 'NOT_IMPLEMENTED'
        ok = $true
        query = [pscustomobject][ordered]@{
            sourceSurface = $SourceSurface
            code = $Code
        }
        selectionStatus = if ($bindings.Count -eq 1) {
            'SINGLE_CONTEXT'
        }
        else {
            'CONTEXT_REQUIRED'
        }
        notices = @(
            'PROJECT_NOT_READ',
            'PROJECT_CONTEXT_NOT_EVALUATED',
            'NO_EXECUTION'
        )
        codeExplanation = $context.codeExplanationByKey[$codeKey]
        contexts = $bindings
        treatments = $treatments
        actions = $actions
    }
    [void](Assert-MakerGuardResolutionGuidanceReport -Report $report -Context $context)

    $outputText = if ($Format -eq 'Json') {
        $report | ConvertTo-Json -Depth 100
    }
    else {
        @(Get-MakerGuardResolutionTextLines -Report $report) -join [Environment]::NewLine
    }
    if ([System.Text.Encoding]::UTF8.GetByteCount($outputText) -gt 262144) {
        Write-MakerGuardResolutionError -ErrorCode 'RESOLUTION_REPORT_TOO_LARGE' -OutputFormat $Format
        exit 2
    }
    Write-Output $outputText
    exit 0
}
catch {
    Write-MakerGuardResolutionError -ErrorCode 'RESOLUTION_INTERNAL_ERROR' -OutputFormat $Format
    exit 2
}
