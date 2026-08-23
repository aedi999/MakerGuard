Set-StrictMode -Version Latest

$script:MakerGuardProtocolAssetsDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'assets'
$script:MakerGuardProtocolContextCache = $null

function Assert-MakerGuardProtocolCondition {
    [CmdletBinding()]
    param([Parameter(Mandatory)][bool]$Condition)

    if (-not $Condition) {
        throw 'MAKERGUARD_PROTOCOL_VALIDATION_FAILED'
    }
}

function Test-MakerGuardProtocolSetEqual {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Left = @(),
        [AllowEmptyCollection()][object[]]$Right = @()
    )

    $leftValues = [string[]]@($Left | ForEach-Object { [string]$_ })
    $rightValues = [string[]]@($Right | ForEach-Object { [string]$_ })
    $leftSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($value in $leftValues) {
        if (-not $leftSet.Add($value)) {
            return $false
        }
    }
    $rightSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($value in $rightValues) {
        if (-not $rightSet.Add($value)) {
            return $false
        }
    }
    return $leftSet.SetEquals($rightSet)
}

function Get-MakerGuardProtocolJsonAsset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(1, 1048576)][int]$MaxBytes
    )

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    Assert-MakerGuardProtocolCondition -Condition (-not $item.PSIsContainer)
    Assert-MakerGuardProtocolCondition -Condition (
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0
    )
    Assert-MakerGuardProtocolCondition -Condition ($item.Length -le $MaxBytes)

    $bytes = [System.IO.File]::ReadAllBytes($item.FullName)
    Assert-MakerGuardProtocolCondition -Condition ($bytes.Length -le $MaxBytes)
    $hasUtf8Bom = $bytes.Length -ge 3 -and
        $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    Assert-MakerGuardProtocolCondition -Condition (-not $hasUtf8Bom)

    $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $raw = $strictUtf8.GetString($bytes)
    $value = $raw | ConvertFrom-Json -Depth 100 -ErrorAction Stop
    return [pscustomobject][ordered]@{
        path = $item.FullName
        bytes = $bytes.Length
        raw = $raw
        value = $value
    }
}

function Get-MakerGuardProtocolContext {
    [CmdletBinding()]
    param()

    if ($null -ne $script:MakerGuardProtocolContextCache) {
        return $script:MakerGuardProtocolContextCache
    }

    try {
        $assetPaths = [ordered]@{
            registry = Join-Path $script:MakerGuardProtocolAssetsDirectory 'diagnostic-registry.v1.json'
            registrySchema = Join-Path $script:MakerGuardProtocolAssetsDirectory 'diagnostic-registry.schema.json'
            invocationSchema = Join-Path $script:MakerGuardProtocolAssetsDirectory 'diagnostic-invocation-error.schema.json'
            preflightSchema = Join-Path $script:MakerGuardProtocolAssetsDirectory 'preflight-report.schema.json'
            diagnosticSchema = Join-Path $script:MakerGuardProtocolAssetsDirectory 'diagnostic-report.schema.json'
        }
        $registryAsset = Get-MakerGuardProtocolJsonAsset -Path $assetPaths.registry -MaxBytes 524288
        $registrySchemaAsset = Get-MakerGuardProtocolJsonAsset -Path $assetPaths.registrySchema -MaxBytes 262144
        $invocationSchemaAsset = Get-MakerGuardProtocolJsonAsset -Path $assetPaths.invocationSchema -MaxBytes 262144
        $preflightSchemaAsset = Get-MakerGuardProtocolJsonAsset -Path $assetPaths.preflightSchema -MaxBytes 262144
        $diagnosticSchemaAsset = Get-MakerGuardProtocolJsonAsset -Path $assetPaths.diagnosticSchema -MaxBytes 262144
        $assetBytes = $registryAsset.bytes + $registrySchemaAsset.bytes +
            $invocationSchemaAsset.bytes + $preflightSchemaAsset.bytes +
            $diagnosticSchemaAsset.bytes
        Assert-MakerGuardProtocolCondition -Condition ($assetBytes -le 1048576)

        $registrySchemaValid = Test-Json -Json $registryAsset.raw `
            -SchemaFile $registrySchemaAsset.path -ErrorAction Stop
        Assert-MakerGuardProtocolCondition -Condition ([bool]$registrySchemaValid)

        $registry = $registryAsset.value
        $codeEntries = @($registry.codeEntries)
        $actionEntries = @($registry.actionEntries)
        $contexts = @($registry.emissionContexts)
        Assert-MakerGuardProtocolCondition -Condition ($registry.executionAvailability -eq 'NOT_IMPLEMENTED')
        Assert-MakerGuardProtocolCondition -Condition ($codeEntries.Count -eq 218)
        Assert-MakerGuardProtocolCondition -Condition ($actionEntries.Count -eq 30)
        Assert-MakerGuardProtocolCondition -Condition ($contexts.Count -eq 269)

        $sourceCounts = @{
            PREFLIGHT_REASON = 92
            DIAGNOSTIC_CODE = 108
            PREFLIGHT_INVOCATION_ERROR = 11
            DIAGNOSTIC_INVOCATION_ERROR = 7
        }
        foreach ($sourceSurface in $sourceCounts.Keys) {
            $actualCount = @($codeEntries | Where-Object sourceSurface -eq $sourceSurface).Count
            Assert-MakerGuardProtocolCondition -Condition (
                $actualCount -eq $sourceCounts[$sourceSurface]
            )
        }

        $codeKeySet = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::Ordinal
        )
        $codeEntryByKey = @{}
        foreach ($entry in $codeEntries) {
            $key = '{0}|{1}' -f $entry.sourceSurface, $entry.code
            Assert-MakerGuardProtocolCondition -Condition ($codeKeySet.Add($key))
            $codeEntryByKey[$key] = $entry
        }
        $actionIdSet = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::Ordinal
        )
        foreach ($entry in $actionEntries) {
            Assert-MakerGuardProtocolCondition -Condition ($actionIdSet.Add([string]$entry.actionId))
        }

        $contextKindCounts = @{
            PREFLIGHT_CHECK = 100
            PREFLIGHT_ACTION = 43
            DIAGNOSTIC = 108
            INVOCATION_ERROR = 18
        }
        foreach ($kind in $contextKindCounts.Keys) {
            $actualCount = @($contexts | Where-Object kind -eq $kind).Count
            Assert-MakerGuardProtocolCondition -Condition ($actualCount -eq $contextKindCounts[$kind])
        }

        $contextKeySet = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::Ordinal
        )
        foreach ($contextEntry in $contexts) {
            $expectedSource = switch ($contextEntry.kind) {
                'PREFLIGHT_CHECK' { 'PREFLIGHT_REASON' }
                'PREFLIGHT_ACTION' { 'PREFLIGHT_REASON' }
                'DIAGNOSTIC' { 'DIAGNOSTIC_CODE' }
                'INVOCATION_ERROR' { [string]$contextEntry.sourceSurface }
                default { throw 'MAKERGUARD_PROTOCOL_VALIDATION_FAILED' }
            }
            Assert-MakerGuardProtocolCondition -Condition (
                $codeKeySet.Contains(('{0}|{1}' -f $expectedSource, $contextEntry.code))
            )
            $sourceCodeEntry = $codeEntryByKey[('{0}|{1}' -f $expectedSource, $contextEntry.code)]
            if ($contextEntry.kind -eq 'INVOCATION_ERROR') {
                Assert-MakerGuardProtocolCondition -Condition (
                    Test-MakerGuardProtocolSetEqual -Left @($sourceCodeEntry.categories) `
                        -Right @('INVOCATION')
                )
                Assert-MakerGuardProtocolCondition -Condition (
                    $sourceCodeEntry.treatmentRequirement -eq 'REQUIRED'
                )
            }
            else {
                Assert-MakerGuardProtocolCondition -Condition (
                    @($sourceCodeEntry.categories) -contains [string]$contextEntry.category
                )
            }
            if ($contextEntry.kind -eq 'DIAGNOSTIC') {
                $expectedTreatment = if ($contextEntry.severity -eq 'INFO') {
                    'OPTIONAL'
                }
                else {
                    'REQUIRED'
                }
                Assert-MakerGuardProtocolCondition -Condition (
                    $sourceCodeEntry.treatmentRequirement -eq $expectedTreatment
                )
            }
            if ($contextEntry.kind -eq 'PREFLIGHT_ACTION') {
                $expectedTreatment = if ($contextEntry.requirement -eq 'GUIDANCE') {
                    'OPTIONAL'
                }
                else {
                    'REQUIRED'
                }
                Assert-MakerGuardProtocolCondition -Condition (
                    $sourceCodeEntry.treatmentRequirement -eq $expectedTreatment
                )
            }
            $contextKey = switch ($contextEntry.kind) {
                'PREFLIGHT_CHECK' {
                    '{0}|{1}|{2}|{3}|{4}' -f $contextEntry.kind, $contextEntry.code,
                        $contextEntry.checkId, $contextEntry.category, $contextEntry.reportStatus
                }
                'PREFLIGHT_ACTION' {
                    '{0}|{1}|{2}|{3}|{4}|{5}' -f $contextEntry.kind, $contextEntry.code,
                        $contextEntry.actionId, $contextEntry.category,
                        $contextEntry.requirement, $contextEntry.artifact
                }
                'DIAGNOSTIC' { '{0}|{1}' -f $contextEntry.kind, $contextEntry.code }
                'INVOCATION_ERROR' {
                    '{0}|{1}|{2}' -f $contextEntry.kind, $contextEntry.sourceSurface,
                        $contextEntry.code
                }
            }
            Assert-MakerGuardProtocolCondition -Condition ($contextKeySet.Add($contextKey))
            if ($contextEntry.kind -eq 'PREFLIGHT_ACTION') {
                Assert-MakerGuardProtocolCondition -Condition (
                    $actionIdSet.Contains([string]$contextEntry.actionId)
                )
            }
            if ($contextEntry.kind -eq 'PREFLIGHT_CHECK') {
                foreach ($linkedAction in @($contextEntry.linkedActions)) {
                    Assert-MakerGuardProtocolCondition -Condition (
                        $actionIdSet.Contains([string]$linkedAction.actionId)
                    )
                    $linkedContextKey = 'PREFLIGHT_ACTION|{0}|{1}|{2}|{3}|{4}' -f
                        $linkedAction.actionReasonCode, $linkedAction.actionId,
                        $linkedAction.category, $linkedAction.requirement, $linkedAction.artifact
                    $linkedContextCount = @($contexts | Where-Object {
                            $_.kind -eq 'PREFLIGHT_ACTION' -and
                            ('PREFLIGHT_ACTION|{0}|{1}|{2}|{3}|{4}' -f $_.code, $_.actionId,
                                $_.category, $_.requirement, $_.artifact) -eq $linkedContextKey
                        }).Count
                    Assert-MakerGuardProtocolCondition -Condition ($linkedContextCount -eq 1)
                }
            }
        }

        $tools = @($registry.hostCodeExpansion.tools)
        $suffixes = @($registry.hostCodeExpansion.suffixes)
        $expectedHostCodes = [System.Collections.Generic.List[string]]::new()
        [void]$expectedHostCodes.Add('HOST.POWERSHELL_UNSUPPORTED')
        [void]$expectedHostCodes.Add('HOST.UNSUPPORTED_PLATFORM')
        foreach ($tool in $tools) {
            foreach ($suffix in $suffixes) {
                [void]$expectedHostCodes.Add(('HOST.{0}_{1}' -f $tool, $suffix))
            }
        }
        $actualHostCodes = @(
            $codeEntries |
                Where-Object { $_.sourceSurface -eq 'DIAGNOSTIC_CODE' -and $_.code -like 'HOST.*' } |
                ForEach-Object code
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $expectedHostCodes.ToArray() -Right $actualHostCodes
        )

        $preflightSchema = $preflightSchemaAsset.value
        $diagnosticSchema = $diagnosticSchemaAsset.value
        $invocationSchema = $invocationSchemaAsset.value
        $preflightCodes = @(
            $codeEntries | Where-Object sourceSurface -eq 'PREFLIGHT_REASON' | ForEach-Object code
        )
        $diagnosticCodes = @(
            $codeEntries | Where-Object sourceSurface -eq 'DIAGNOSTIC_CODE' | ForEach-Object code
        )
        $preflightErrors = @(
            $codeEntries |
                Where-Object sourceSurface -eq 'PREFLIGHT_INVOCATION_ERROR' |
                ForEach-Object code
        )
        $diagnosticErrors = @(
            $codeEntries |
                Where-Object sourceSurface -eq 'DIAGNOSTIC_INVOCATION_ERROR' |
                ForEach-Object code
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $preflightCodes `
                -Right @($preflightSchema.'$defs'.reasonCode.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left ([string[]]$actionIdSet) `
                -Right @($preflightSchema.'$defs'.action.properties.actionId.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $diagnosticCodes `
                -Right @($diagnosticSchema.'$defs'.diagnosticCode.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $preflightErrors `
                -Right @($invocationSchema.'$defs'.preflightErrorCode.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $diagnosticErrors `
                -Right @($invocationSchema.'$defs'.diagnosticErrorCode.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $preflightErrors `
                -Right @($preflightSchema.'$defs'.invocationError.properties.errorCode.enum)
        )

        $encodingIssueCodes = @(
            $contexts | Where-Object {
                $_.kind -eq 'DIAGNOSTIC' -and
                @($_.allowedReportLocations) -contains 'FILE_ANALYSIS_ISSUE'
            } | ForEach-Object code
        )
        $shellIssueCodes = @(
            $contexts | Where-Object {
                $_.kind -eq 'DIAGNOSTIC' -and
                @($_.allowedReportLocations) -contains 'SHELL_ANALYSIS_ISSUE'
            } | ForEach-Object code
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $encodingIssueCodes `
                -Right @($diagnosticSchema.'$defs'.encodingIssueCode.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left $shellIssueCodes `
                -Right @($diagnosticSchema.'$defs'.shellIssueCode.enum)
        )

        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left @($registry.stateEnums.preflightReadiness) `
                -Right @($preflightSchema.'$defs'.report.properties.readiness.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left @($registry.stateEnums.preflightDisposition) `
                -Right @($preflightSchema.'$defs'.report.properties.overallDisposition.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left @($registry.stateEnums.preflightCheckStatus) `
                -Right @($preflightSchema.'$defs'.check.properties.status.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left @($registry.stateEnums.diagnosticResultCode) `
                -Right @($diagnosticSchema.properties.resultCode.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left @($registry.stateEnums.diagnosticDisposition) `
                -Right @($diagnosticSchema.'$defs'.summary.properties.overallDisposition.enum)
        )
        Assert-MakerGuardProtocolCondition -Condition (
            Test-MakerGuardProtocolSetEqual -Left @($registry.stateEnums.diagnosticSeverity) `
                -Right @($diagnosticSchema.'$defs'.finding.properties.severity.enum)
        )

        $script:MakerGuardProtocolContextCache = [pscustomobject][ordered]@{
            registry = $registry
            registryPath = $registryAsset.path
            preflightSchemaPath = $preflightSchemaAsset.path
            diagnosticSchemaPath = $diagnosticSchemaAsset.path
            invocationSchemaPath = $invocationSchemaAsset.path
            assetBytes = $assetBytes
        }
        return $script:MakerGuardProtocolContextCache
    }
    catch {
        throw 'MAKERGUARD_PROTOCOL_VALIDATION_FAILED'
    }
}

function Assert-MakerGuardPreflightProtocolReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)]$ProtocolContext
    )

    Assert-MakerGuardProtocolCondition -Condition ($Report.ok -eq $true)
    $contexts = @($ProtocolContext.registry.emissionContexts)
    $expectedActions = @{}
    $checkIdSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($check in @($Report.checks)) {
        Assert-MakerGuardProtocolCondition -Condition ($checkIdSet.Add([string]$check.id))
        $matchingContext = @($contexts | Where-Object {
            $_.kind -eq 'PREFLIGHT_CHECK' -and $_.code -eq $check.reasonCode -and
            $_.checkId -eq $check.id -and $_.category -eq $check.category -and
            $_.reportStatus -eq $check.status
        })
        Assert-MakerGuardProtocolCondition -Condition ($matchingContext.Count -eq 1)
        foreach ($linkedAction in @($matchingContext[0].linkedActions)) {
            $expectedKey = '{0}|{1}|{2}|{3}|{4}' -f $linkedAction.actionId,
                $linkedAction.category, $linkedAction.requirement,
                $linkedAction.actionReasonCode, $linkedAction.artifact
            if ($expectedActions.ContainsKey([string]$linkedAction.actionId)) {
                Assert-MakerGuardProtocolCondition -Condition (
                    $expectedActions[[string]$linkedAction.actionId] -eq $expectedKey
                )
            }
            else {
                $expectedActions[[string]$linkedAction.actionId] = $expectedKey
            }
        }
    }

    $actualActions = @($Report.preparationPlan)
    Assert-MakerGuardProtocolCondition -Condition ($actualActions.Count -eq $expectedActions.Count)
    $actualActionIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    for ($index = 0; $index -lt $actualActions.Count; $index++) {
        $action = $actualActions[$index]
        Assert-MakerGuardProtocolCondition -Condition ($action.sequence -eq ($index + 1))
        Assert-MakerGuardProtocolCondition -Condition ($actualActionIds.Add([string]$action.actionId))
        $actualKey = '{0}|{1}|{2}|{3}|{4}' -f $action.actionId, $action.category,
            $action.requirement, $action.reasonCode, $action.artifact
        Assert-MakerGuardProtocolCondition -Condition (
            $expectedActions.ContainsKey([string]$action.actionId) -and
            $expectedActions[[string]$action.actionId] -eq $actualKey
        )
        $actionContextCount = @($contexts | Where-Object {
            $_.kind -eq 'PREFLIGHT_ACTION' -and $_.code -eq $action.reasonCode -and
            $_.actionId -eq $action.actionId -and $_.category -eq $action.category -and
            $_.requirement -eq $action.requirement -and $_.artifact -eq $action.artifact
        }).Count
        Assert-MakerGuardProtocolCondition -Condition ($actionContextCount -eq 1)
    }

    $statusProperties = [ordered]@{
        PASS = 'passCount'
        ACTION_REQUIRED = 'actionRequiredCount'
        DECISION_REQUIRED = 'decisionRequiredCount'
        BLOCKED = 'blockedCount'
        NOT_APPLICABLE = 'notApplicableCount'
        GUIDANCE = 'guidanceCount'
    }
    foreach ($status in $statusProperties.Keys) {
        $actualCount = @($Report.checks | Where-Object status -eq $status).Count
        $summaryProperty = $statusProperties[$status]
        Assert-MakerGuardProtocolCondition -Condition (
            $Report.summary.$summaryProperty -eq $actualCount
        )
    }
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.summary.requiredActionCount -eq
        @($actualActions | Where-Object requirement -eq 'REQUIRED').Count
    )
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.summary.guidanceActionCount -eq
        @($actualActions | Where-Object requirement -eq 'GUIDANCE').Count
    )

    $expectedReadiness = if ($Report.summary.blockedCount -gt 0) {
        'BLOCKED'
    }
    elseif ($Report.summary.decisionRequiredCount -gt 0) {
        'DECISIONS_REQUIRED'
    }
    elseif ($Report.summary.actionRequiredCount -gt 0) {
        'ACTIONS_REQUIRED'
    }
    else {
        'READY'
    }
    Assert-MakerGuardProtocolCondition -Condition ($Report.readiness -eq $expectedReadiness)
    $expectedDisposition = if ($expectedReadiness -eq 'READY') { 'CONTINUE' } else { 'HOLD' }
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.overallDisposition -eq $expectedDisposition
    )
}

function Assert-MakerGuardDiagnosticProtocolReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)]$ProtocolContext
    )

    $diagnosticContexts = @(
        $ProtocolContext.registry.emissionContexts | Where-Object kind -eq 'DIAGNOSTIC'
    )
    $contextByCode = @{}
    foreach ($entry in $diagnosticContexts) {
        Assert-MakerGuardProtocolCondition -Condition (-not $contextByCode.ContainsKey([string]$entry.code))
        $contextByCode[[string]$entry.code] = $entry
    }

    $findingCodes = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($finding in @($Report.findings)) {
        Assert-MakerGuardProtocolCondition -Condition (
            $contextByCode.ContainsKey([string]$finding.code)
        )
        $entry = $contextByCode[[string]$finding.code]
        Assert-MakerGuardProtocolCondition -Condition (
            @($entry.allowedReportLocations) -contains 'FINDINGS'
        )
        Assert-MakerGuardProtocolCondition -Condition ($finding.category -eq $entry.category)
        Assert-MakerGuardProtocolCondition -Condition ($finding.severity -eq $entry.severity)
        [void]$findingCodes.Add([string]$finding.code)
    }

    $severityRank = @{ ERROR = 0; WARNING = 1; INFO = 2 }
    foreach ($issue in @($Report.fileAnalysis.issues)) {
        $expectedSeverity = 'INFO'
        foreach ($code in @($issue.codes)) {
            Assert-MakerGuardProtocolCondition -Condition ($contextByCode.ContainsKey([string]$code))
            $entry = $contextByCode[[string]$code]
            Assert-MakerGuardProtocolCondition -Condition (
                @($entry.allowedReportLocations) -contains 'FILE_ANALYSIS_ISSUE'
            )
            Assert-MakerGuardProtocolCondition -Condition ($findingCodes.Contains([string]$code))
            if ($severityRank[[string]$entry.severity] -lt $severityRank[$expectedSeverity]) {
                $expectedSeverity = [string]$entry.severity
            }
        }
        Assert-MakerGuardProtocolCondition -Condition ($issue.severity -eq $expectedSeverity)
    }
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.fileAnalysis.issuesIncludedCount -eq @($Report.fileAnalysis.issues).Count
    )
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.fileAnalysis.issueFileCount -ge $Report.fileAnalysis.issuesIncludedCount
    )

    foreach ($issue in @($Report.shellAnalysis.issues)) {
        Assert-MakerGuardProtocolCondition -Condition (
            $contextByCode.ContainsKey([string]$issue.code)
        )
        $entry = $contextByCode[[string]$issue.code]
        Assert-MakerGuardProtocolCondition -Condition (
            @($entry.allowedReportLocations) -contains 'SHELL_ANALYSIS_ISSUE'
        )
        Assert-MakerGuardProtocolCondition -Condition ($issue.severity -eq $entry.severity)
        Assert-MakerGuardProtocolCondition -Condition ($findingCodes.Contains([string]$issue.code))
    }
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.shellAnalysis.issuesIncludedCount -eq @($Report.shellAnalysis.issues).Count
    )
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.shellAnalysis.issueCount -ge $Report.shellAnalysis.issuesIncludedCount
    )

    $errorCount = @($Report.findings | Where-Object severity -eq 'ERROR').Count
    $warningCount = @($Report.findings | Where-Object severity -eq 'WARNING').Count
    $infoCount = @($Report.findings | Where-Object severity -eq 'INFO').Count
    Assert-MakerGuardProtocolCondition -Condition ($Report.summary.errorCount -eq $errorCount)
    Assert-MakerGuardProtocolCondition -Condition ($Report.summary.warningCount -eq $warningCount)
    Assert-MakerGuardProtocolCondition -Condition ($Report.summary.infoCount -eq $infoCount)
    $expectedResult = if ($errorCount -gt 0) {
        'ISSUES_FOUND'
    }
    elseif ($warningCount -gt 0) {
        'WARNINGS'
    }
    else {
        'PASS'
    }
    Assert-MakerGuardProtocolCondition -Condition ($Report.resultCode -eq $expectedResult)
    $expectedDisposition = if ($errorCount -gt 0) { 'HOLD' } else { 'CONTINUE' }
    Assert-MakerGuardProtocolCondition -Condition (
        $Report.summary.overallDisposition -eq $expectedDisposition
    )
}

function Assert-MakerGuardProtocolObject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet(
            'PREFLIGHT_REPORT', 'DIAGNOSTIC_REPORT',
            'PREFLIGHT_INVOCATION_ERROR', 'DIAGNOSTIC_INVOCATION_ERROR'
        )][string]$Surface,
        [Parameter(Mandatory)]$InputObject
    )

    try {
        $protocolContext = Get-MakerGuardProtocolContext
        $json = $InputObject | ConvertTo-Json -Depth 100 -Compress
        $reportBytes = [System.Text.Encoding]::UTF8.GetByteCount($json)
        Assert-MakerGuardProtocolCondition -Condition ($reportBytes -le 262144)
        Assert-MakerGuardProtocolCondition -Condition (
            ($protocolContext.assetBytes + $reportBytes) -le 1310720
        )

        $schemaPath = if ($Surface -eq 'PREFLIGHT_REPORT') {
            $protocolContext.preflightSchemaPath
        }
        elseif ($Surface -eq 'DIAGNOSTIC_REPORT') {
            $protocolContext.diagnosticSchemaPath
        }
        else {
            $protocolContext.invocationSchemaPath
        }
        $schemaValid = Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction Stop
        Assert-MakerGuardProtocolCondition -Condition ([bool]$schemaValid)

        switch ($Surface) {
            'PREFLIGHT_REPORT' {
                Assert-MakerGuardPreflightProtocolReport -Report $InputObject `
                    -ProtocolContext $protocolContext
            }
            'DIAGNOSTIC_REPORT' {
                Assert-MakerGuardDiagnosticProtocolReport -Report $InputObject `
                    -ProtocolContext $protocolContext
            }
            'PREFLIGHT_INVOCATION_ERROR' {
                $matches = @($protocolContext.registry.emissionContexts | Where-Object {
                    $_.kind -eq 'INVOCATION_ERROR' -and
                    $_.sourceSurface -eq 'PREFLIGHT_INVOCATION_ERROR' -and
                    $_.code -eq $InputObject.errorCode
                })
                Assert-MakerGuardProtocolCondition -Condition ($matches.Count -eq 1)
            }
            'DIAGNOSTIC_INVOCATION_ERROR' {
                $matches = @($protocolContext.registry.emissionContexts | Where-Object {
                    $_.kind -eq 'INVOCATION_ERROR' -and
                    $_.sourceSurface -eq 'DIAGNOSTIC_INVOCATION_ERROR' -and
                    $_.code -eq $InputObject.errorCode
                })
                Assert-MakerGuardProtocolCondition -Condition ($matches.Count -eq 1)
            }
        }
        return $true
    }
    catch {
        throw 'MAKERGUARD_PROTOCOL_VALIDATION_FAILED'
    }
}
