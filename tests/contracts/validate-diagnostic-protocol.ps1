[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$skillRoot = Join-Path $projectRoot 'skills\ship-ai-project-safely'
$assetRoot = Join-Path $skillRoot 'assets'
$scriptRoot = Join-Path $skillRoot 'scripts'
$validatorScript = Join-Path $scriptRoot 'validate-diagnostic-protocol.ps1'
$preflightScript = Join-Path $scriptRoot 'invoke-preflight.ps1'
$diagnosticScript = Join-Path $scriptRoot 'invoke-diagnostics.ps1'
$pwshCommand = (Get-Command pwsh.exe -ErrorAction Stop).Source
$strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
$failures = [System.Collections.Generic.List[string]]::new()
$assertionCount = 0
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) (
    'MakerGuard-C0a-{0}' -f [Guid]::NewGuid().ToString('N')
)

function Assert-ProtocolTest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )

    $script:assertionCount++
    if (-not $Condition) {
        [void]$script:failures.Add($Message)
    }
}

function Copy-ProtocolJsonValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Value)

    return ($Value | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json -Depth 100)
}

function Test-ProtocolObjectRejected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Surface,
        [Parameter(Mandatory)]$Value
    )

    try {
        [void](Assert-MakerGuardProtocolObject -Surface $Surface -InputObject $Value)
        return $false
    }
    catch {
        return $true
    }
}

function Invoke-ProtocolTestProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments,
        [ValidateRange(1000, 120000)][int]$TimeoutMilliseconds = 30000
    )

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $script:pwshCommand
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $startInfo.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    foreach ($argument in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $ScriptPath) + $Arguments) {
        [void]$startInfo.ArgumentList.Add($argument)
    }

    $process = [System.Diagnostics.Process]::new()
    try {
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'PROTOCOL_TEST_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            try { $process.Kill($true) } catch { }
            throw 'PROTOCOL_TEST_PROCESS_TIMEOUT'
        }
        return [pscustomobject][ordered]@{
            exitCode = $process.ExitCode
            stdout = $stdoutTask.GetAwaiter().GetResult()
            stderr = $stderrTask.GetAwaiter().GetResult()
        }
    }
    finally {
        $process.Dispose()
    }
}

function Test-RegistryMutationRejected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Mutator,
        [Parameter(Mandatory)]$OriginalProtocolContext,
        [Parameter(Mandatory)][string]$OriginalAssetsDirectory
    )

    $mutationAssets = Join-Path $script:tempRoot ('registry-' + $Name)
    $null = New-Item -ItemType Directory -Path $mutationAssets -Force
    foreach ($fileName in @(
        'diagnostic-registry.v1.json',
        'diagnostic-registry.schema.json',
        'diagnostic-invocation-error.schema.json',
        'preflight-report.schema.json',
        'diagnostic-report.schema.json'
    )) {
        Copy-Item -LiteralPath (Join-Path $script:assetRoot $fileName) `
            -Destination (Join-Path $mutationAssets $fileName)
    }

    $registryPath = Join-Path $mutationAssets 'diagnostic-registry.v1.json'
    $registry = Get-Content -LiteralPath $registryPath -Raw -Encoding utf8 |
        ConvertFrom-Json -Depth 100
    & $Mutator $registry
    $mutatedJson = $registry | ConvertTo-Json -Depth 100
    [System.IO.File]::WriteAllText($registryPath, $mutatedJson, $script:strictUtf8)

    $rejected = $false
    try {
        $script:MakerGuardProtocolAssetsDirectory = $mutationAssets
        $script:MakerGuardProtocolContextCache = $null
        try {
            [void](Get-MakerGuardProtocolContext)
        }
        catch {
            $rejected = $true
        }
    }
    finally {
        $script:MakerGuardProtocolAssetsDirectory = $OriginalAssetsDirectory
        $script:MakerGuardProtocolContextCache = $OriginalProtocolContext
    }
    return $rejected
}

$null = New-Item -ItemType Directory -Path $tempRoot
try {
    . $validatorScript
    . (Join-Path $scriptRoot 'probe-host.ps1')
    . (Join-Path $scriptRoot 'check-dependencies.ps1')
    . (Join-Path $scriptRoot 'check-project-readiness.ps1')

    $protocolContext = Get-MakerGuardProtocolContext
    $registry = $protocolContext.registry
    Assert-ProtocolTest ($registry.registryVersion -eq 'V1.9-B1-C0a') `
        'Registry version must be V1.9-B1-C0a.'
    Assert-ProtocolTest ($registry.executionAvailability -eq 'NOT_IMPLEMENTED') `
        'C0a must not claim repair execution.'
    Assert-ProtocolTest ($registry.codeEntries.Count -eq 218) `
        'Registry must contain exactly 218 source-qualified codes.'
    Assert-ProtocolTest ($registry.actionEntries.Count -eq 30) `
        'Registry must contain exactly 30 action IDs.'
    Assert-ProtocolTest ($registry.emissionContexts.Count -eq 269) `
        'Registry must contain exactly 269 emission contexts.'
    Assert-ProtocolTest ((Get-Item -LiteralPath (Join-Path $assetRoot 'diagnostic-registry.v1.json')).Length -le 524288) `
        'Registry must stay within 512 KiB.'
    foreach ($schemaName in @(
        'diagnostic-registry.schema.json',
        'diagnostic-invocation-error.schema.json',
        'diagnostic-report.schema.json'
    )) {
        Assert-ProtocolTest ((Get-Item -LiteralPath (Join-Path $assetRoot $schemaName)).Length -le 262144) `
            ('Schema exceeds 256 KiB: {0}' -f $schemaName)
    }

    $sourceCounts = @{}
    foreach ($group in @($registry.codeEntries | Group-Object sourceSurface)) {
        $sourceCounts[$group.Name] = $group.Count
    }
    Assert-ProtocolTest ($sourceCounts.PREFLIGHT_REASON -eq 92) `
        'Preflight reason code count must be 92.'
    Assert-ProtocolTest ($sourceCounts.DIAGNOSTIC_CODE -eq 108) `
        'Diagnostic code count must be 108.'
    Assert-ProtocolTest ($sourceCounts.PREFLIGHT_INVOCATION_ERROR -eq 11) `
        'Preflight invocation error count must be 11.'
    Assert-ProtocolTest ($sourceCounts.DIAGNOSTIC_INVOCATION_ERROR -eq 7) `
        'Diagnostic invocation error count must be 7.'

    $expectedHostCodes = [System.Collections.Generic.List[string]]::new()
    [void]$expectedHostCodes.Add('HOST.POWERSHELL_UNSUPPORTED')
    [void]$expectedHostCodes.Add('HOST.UNSUPPORTED_PLATFORM')
    foreach ($tool in @($registry.hostCodeExpansion.tools)) {
        foreach ($suffix in @($registry.hostCodeExpansion.suffixes)) {
            [void]$expectedHostCodes.Add(('HOST.{0}_{1}' -f $tool, $suffix))
        }
    }
    $actualHostCodes = @(
        $registry.codeEntries | Where-Object {
            $_.sourceSurface -eq 'DIAGNOSTIC_CODE' -and $_.code -like 'HOST.*'
        } | ForEach-Object code
    )
    Assert-ProtocolTest (Test-MakerGuardProtocolSetEqual $expectedHostCodes.ToArray() $actualHostCodes) `
        'Host code cross-product must be exact.'

    $preflightReport = Get-MakerGuardProjectReadiness -ProjectRoot $projectRoot `
        -ProjectType Unspecified -TargetPlatform Unspecified -LineEndingPolicy Unspecified
    Assert-ProtocolTest (Assert-MakerGuardProtocolObject PREFLIGHT_REPORT $preflightReport) `
        'A real preflight producer report must pass the gate.'
    Assert-ProtocolTest ($preflightReport.preparationPlan.Count -ge 3) `
        'Unspecified preflight fixture must expose decision actions for mutation tests.'

    $diagnosticProcess = Invoke-ProtocolTestProcess -ScriptPath $diagnosticScript -Arguments @(
        '-ProjectPath', $projectRoot, '-Format', 'Json'
    ) -TimeoutMilliseconds 60000
    Assert-ProtocolTest ($diagnosticProcess.exitCode -in @(0, 1)) `
        'A real diagnostic report must complete with exit 0 or 1.'
    Assert-ProtocolTest ([string]::IsNullOrWhiteSpace($diagnosticProcess.stderr)) `
        'A real diagnostic report must not write stderr.'
    $diagnosticReport = $diagnosticProcess.stdout | ConvertFrom-Json -Depth 100
    Assert-ProtocolTest (Assert-MakerGuardProtocolObject DIAGNOSTIC_REPORT $diagnosticReport) `
        'A real diagnostic producer report must pass the gate.'
    $diagnosticJsonBytes = [System.Text.Encoding]::UTF8.GetByteCount(
        ($diagnosticReport | ConvertTo-Json -Depth 100 -Compress)
    )
    Assert-ProtocolTest ($diagnosticJsonBytes -le 262144) `
        'Diagnostic report must stay within 256 KiB.'
    Assert-ProtocolTest (($protocolContext.assetBytes + $diagnosticJsonBytes) -le 1310720) `
        'Registry, schemas and report must stay within the 1280 KiB read budget.'

    $preflightError = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        preflightVersion = 'V1.8-B1-R0'
        ok = $false
        errorCode = 'PROJECT_PATH_UNAVAILABLE'
    }
    $diagnosticError = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        diagnosticVersion = 'V1.7-B1-D3'
        ok = $false
        errorCode = 'PROJECT_PATH_UNAVAILABLE'
    }
    Assert-ProtocolTest (Assert-MakerGuardProtocolObject PREFLIGHT_INVOCATION_ERROR $preflightError) `
        'Known preflight invocation error must pass.'
    Assert-ProtocolTest (Assert-MakerGuardProtocolObject DIAGNOSTIC_INVOCATION_ERROR $diagnosticError) `
        'Known diagnostic invocation error must pass.'
    $unknownInvocation = Copy-ProtocolJsonValue $diagnosticError
    $unknownInvocation.errorCode = 'PROJECT_PATH_LOOKS_VALID_BUT_IS_UNKNOWN'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_INVOCATION_ERROR $unknownInvocation) `
        'Unknown invocation error must be rejected.'

    $diagnosticWithFinding = Copy-ProtocolJsonValue $diagnosticReport
    $registeredInfoFinding = [pscustomobject][ordered]@{
        code = 'ENCODING.UTF8_BOM_PRESENT'
        category = 'ENCODING'
        severity = 'INFO'
        title = 'Registered protocol fixture'
        explanation = 'Synthetic in-memory fixture for contract validation.'
        safeAction = 'No action is executed by this fixture.'
        evidence = @('PROTOCOL_FIXTURE')
    }
    $diagnosticWithFinding.findings = @($diagnosticWithFinding.findings) + @($registeredInfoFinding)
    $diagnosticWithFinding.summary.infoCount++
    Assert-ProtocolTest (Assert-MakerGuardProtocolObject DIAGNOSTIC_REPORT $diagnosticWithFinding) `
        'A registered diagnostic finding tuple must pass.'

    $prefixValidUnknown = Copy-ProtocolJsonValue $diagnosticWithFinding
    $prefixValidUnknown.findings[-1].code = 'HOST.GIT_VERSION_UNKNOWN'
    $prefixValidUnknown.findings[-1].category = 'HOST_ENV'
    $prefixValidUnknown.findings[-1].severity = 'WARNING'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $prefixValidUnknown) `
        'Prefix-valid but unregistered diagnostic code must be rejected.'
    $wrongHostSuffix = Copy-ProtocolJsonValue $diagnosticWithFinding
    $wrongHostSuffix.findings[-1].code = 'HOST.GIT_UNKNOWN'
    $wrongHostSuffix.findings[-1].category = 'HOST_ENV'
    $wrongHostSuffix.findings[-1].severity = 'WARNING'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongHostSuffix) `
        'Wrong host suffix must be rejected.'
    $wrongCategory = Copy-ProtocolJsonValue $diagnosticWithFinding
    $wrongCategory.findings[-1].category = 'HOST_ENV'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongCategory) `
        'Registered code with wrong category must be rejected.'
    $wrongSeverity = Copy-ProtocolJsonValue $diagnosticWithFinding
    $wrongSeverity.findings[-1].severity = 'WARNING'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongSeverity) `
        'Registered code with wrong severity must be rejected.'

    $fileIssueReport = Copy-ProtocolJsonValue $diagnosticWithFinding
    $fileIssueReport.fileAnalysis.issues = @($fileIssueReport.fileAnalysis.issues) + @(
        [pscustomobject][ordered]@{
            fileRef = ('0' * 64)
            extension = 'TXT'
            byteCount = 0
            contentHash = $null
            encoding = 'UTF8_BOM'
            lineEnding = 'LF'
            severity = 'INFO'
            codes = @('ENCODING.UTF8_BOM_PRESENT')
        }
    )
    $fileIssueReport.fileAnalysis.issueFileCount++
    $fileIssueReport.fileAnalysis.issuesIncludedCount++
    Assert-ProtocolTest (Assert-MakerGuardProtocolObject DIAGNOSTIC_REPORT $fileIssueReport) `
        'Registered file-issue location and severity must pass.'
    $wrongIssueSeverity = Copy-ProtocolJsonValue $fileIssueReport
    $wrongIssueSeverity.fileAnalysis.issues[-1].severity = 'WARNING'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongIssueSeverity) `
        'File issue with wrong aggregate severity must be rejected.'
    $wrongIssueCount = Copy-ProtocolJsonValue $fileIssueReport
    $wrongIssueCount.fileAnalysis.issuesIncludedCount++
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongIssueCount) `
        'File issuesIncludedCount must match the included issue records.'
    $illegalIssueLocation = Copy-ProtocolJsonValue $fileIssueReport
    $illegalIssueLocation.fileAnalysis.issues[-1].codes = @('ENCODING.ACCESS_SKIPPED')
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $illegalIssueLocation) `
        'Diagnostic code emitted at an illegal report location must be rejected.'
    $orphanIssue = Copy-ProtocolJsonValue $fileIssueReport
    $orphanIssue.findings = @($orphanIssue.findings | Where-Object code -ne 'ENCODING.UTF8_BOM_PRESENT')
    $orphanIssue.summary.infoCount--
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $orphanIssue) `
        'Issue code without a finding must be rejected.'

    $wrongDiagnosticSummary = Copy-ProtocolJsonValue $diagnosticWithFinding
    $wrongDiagnosticSummary.summary.errorCount++
    $wrongDiagnosticSummary.resultCode = 'ISSUES_FOUND'
    $wrongDiagnosticSummary.summary.overallDisposition = 'HOLD'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongDiagnosticSummary) `
        'Diagnostic summary counts must match findings.'
    $wrongDiagnosticResult = Copy-ProtocolJsonValue $diagnosticWithFinding
    $wrongDiagnosticResult.resultCode = 'ISSUES_FOUND'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongDiagnosticResult) `
        'Diagnostic resultCode must match severity counts.'
    $wrongDiagnosticDisposition = Copy-ProtocolJsonValue $diagnosticWithFinding
    $wrongDiagnosticDisposition.summary.overallDisposition = 'HOLD'
    Assert-ProtocolTest (Test-ProtocolObjectRejected DIAGNOSTIC_REPORT $wrongDiagnosticDisposition) `
        'Diagnostic disposition must match error count.'

    $statusMutant = Copy-ProtocolJsonValue $preflightReport
    $passCheck = @($statusMutant.checks | Where-Object status -eq 'PASS' | Select-Object -First 1)[0]
    $passCheck.status = 'GUIDANCE'
    $statusMutant.summary.passCount--
    $statusMutant.summary.guidanceCount++
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $statusMutant) `
        'Preflight reason/check/status cross-field mutant must be rejected.'
    $duplicateCheckMutant = Copy-ProtocolJsonValue $preflightReport
    $duplicateCheck = Copy-ProtocolJsonValue $duplicateCheckMutant.checks[0]
    $duplicateCheckMutant.checks = @($duplicateCheckMutant.checks) + @($duplicateCheck)
    $duplicateSummaryProperty = switch ($duplicateCheck.status) {
        'PASS' { 'passCount' }
        'ACTION_REQUIRED' { 'actionRequiredCount' }
        'DECISION_REQUIRED' { 'decisionRequiredCount' }
        'BLOCKED' { 'blockedCount' }
        'NOT_APPLICABLE' { 'notApplicableCount' }
        'GUIDANCE' { 'guidanceCount' }
    }
    $duplicateCheckMutant.summary.$duplicateSummaryProperty++
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $duplicateCheckMutant) `
        'Duplicate preflight check ID must be rejected.'
    $actionArtifactMutant = Copy-ProtocolJsonValue $preflightReport
    $actionArtifactMutant.preparationPlan[0].artifact = if (
        $actionArtifactMutant.preparationPlan[0].artifact -eq 'NONE'
    ) { 'HOST_WINDOWS' } else { 'NONE' }
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $actionArtifactMutant) `
        'Preflight action with wrong artifact must be rejected.'
    $actionCategoryMutant = Copy-ProtocolJsonValue $preflightReport
    $actionCategoryMutant.preparationPlan[0].category = if (
        $actionCategoryMutant.preparationPlan[0].category -eq 'INPUT'
    ) { 'HOST' } else { 'INPUT' }
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $actionCategoryMutant) `
        'Preflight action with wrong category must be rejected.'
    $actionRequirementMutant = Copy-ProtocolJsonValue $preflightReport
    $oldRequirement = $actionRequirementMutant.preparationPlan[0].requirement
    $newRequirement = if ($oldRequirement -eq 'REQUIRED') { 'GUIDANCE' } else { 'REQUIRED' }
    $actionRequirementMutant.preparationPlan[0].requirement = $newRequirement
    if ($oldRequirement -eq 'REQUIRED') {
        $actionRequirementMutant.summary.requiredActionCount--
        $actionRequirementMutant.summary.guidanceActionCount++
    }
    else {
        $actionRequirementMutant.summary.guidanceActionCount--
        $actionRequirementMutant.summary.requiredActionCount++
    }
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $actionRequirementMutant) `
        'Preflight action with wrong requirement must be rejected.'

    $missingAction = Copy-ProtocolJsonValue $preflightReport
    $removedAction = $missingAction.preparationPlan[0]
    $missingAction.preparationPlan = @($missingAction.preparationPlan | Select-Object -Skip 1)
    for ($index = 0; $index -lt $missingAction.preparationPlan.Count; $index++) {
        $missingAction.preparationPlan[$index].sequence = $index + 1
    }
    if ($removedAction.requirement -eq 'REQUIRED') {
        $missingAction.summary.requiredActionCount--
    }
    else {
        $missingAction.summary.guidanceActionCount--
    }
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $missingAction) `
        'Missing linked action must be rejected.'
    $duplicateAction = Copy-ProtocolJsonValue $preflightReport
    $duplicate = Copy-ProtocolJsonValue $duplicateAction.preparationPlan[0]
    $duplicate.sequence = $duplicateAction.preparationPlan.Count + 1
    $duplicateAction.preparationPlan = @($duplicateAction.preparationPlan) + @($duplicate)
    if ($duplicate.requirement -eq 'REQUIRED') {
        $duplicateAction.summary.requiredActionCount++
    }
    else {
        $duplicateAction.summary.guidanceActionCount++
    }
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $duplicateAction) `
        'Duplicate action ID must be rejected.'
    $wrongReadiness = Copy-ProtocolJsonValue $preflightReport
    $wrongReadiness.readiness = 'READY'
    $wrongReadiness.overallDisposition = 'CONTINUE'
    Assert-ProtocolTest (Test-ProtocolObjectRejected PREFLIGHT_REPORT $wrongReadiness) `
        'Preflight readiness/disposition must match checks.'

    $originalAssetsDirectory = $script:MakerGuardProtocolAssetsDirectory
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'missing-code' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            $value.codeEntries = @($value.codeEntries | Select-Object -Skip 1)
        }) 'Registry missing-code mutant must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'duplicate-code' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            $copy = Copy-ProtocolJsonValue $value.codeEntries[0]
            $value.codeEntries = @($value.codeEntries) + @($copy)
        }) 'Registry duplicate-code mutant must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'orphan-context' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            $value.codeEntries[0].code = 'DEPENDENCY_RANGE_RENAMED'
        }) 'Registry orphan-context mutant must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'missing-context' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            $value.emissionContexts = @($value.emissionContexts | Select-Object -Skip 1)
        }) 'Registry missing-context mutant must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'duplicate-context' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            $indices = @()
            for ($index = 0; $index -lt $value.emissionContexts.Count; $index++) {
                if ($value.emissionContexts[$index].kind -eq 'DIAGNOSTIC') {
                    $indices += $index
                }
            }
            $value.emissionContexts[$indices[1]] = Copy-ProtocolJsonValue `
                $value.emissionContexts[$indices[0]]
        }) 'Registry duplicate-context mutant must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'wrong-host-suffix' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            $oldCode = 'HOST.GIT_VERSION_FAILED'
            $newCode = 'HOST.GIT_VERSION_UNKNOWN'
            ($value.codeEntries | Where-Object {
                $_.sourceSurface -eq 'DIAGNOSTIC_CODE' -and $_.code -eq $oldCode
            }).code = $newCode
            ($value.emissionContexts | Where-Object {
                $_.kind -eq 'DIAGNOSTIC' -and $_.code -eq $oldCode
            }).code = $newCode
        }) 'Registry wrong-host-suffix mutant must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'wrong-category' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            ($value.codeEntries | Where-Object {
                $_.sourceSurface -eq 'DIAGNOSTIC_CODE' -and $_.code -eq 'HOST.GIT_MISSING'
            }).categories = @('DEPENDENCY')
        }) 'Registry code/context category mismatch must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'wrong-treatment' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            ($value.codeEntries | Where-Object {
                $_.sourceSurface -eq 'DIAGNOSTIC_CODE' -and
                $_.code -eq 'ENCODING.UTF8_BOM_PRESENT'
            }).treatmentRequirement = 'REQUIRED'
        }) 'Registry severity/treatment mismatch must be rejected.'
    Assert-ProtocolTest (Test-RegistryMutationRejected -Name 'forbidden-automation-field' `
        -OriginalProtocolContext $protocolContext -OriginalAssetsDirectory $originalAssetsDirectory `
        -Mutator {
            param($value)
            $value | Add-Member -NotePropertyName automationLevels -NotePropertyValue @('AUTO')
        }) 'C0a registry automation-level field must be rejected.'

    $mutantSkillRoot = Join-Path $tempRoot 'mutant-skill'
    Copy-Item -LiteralPath $skillRoot -Destination $mutantSkillRoot -Recurse
    $mutantDiagnosticScript = Join-Path $mutantSkillRoot 'scripts\invoke-diagnostics.ps1'
    $diagnosticSource = [System.IO.File]::ReadAllText($mutantDiagnosticScript, $strictUtf8)
    $diagnosticMarker = '    [void](Assert-MakerGuardProtocolObject -Surface DIAGNOSTIC_REPORT -InputObject $report)'
    Assert-ProtocolTest ($diagnosticSource.Contains($diagnosticMarker)) `
        'Diagnostic producer gate marker must exist.'
    $diagnosticReplacement = "    `$report.resultCode = 'PRODUCER_MUTANT'" +
        [Environment]::NewLine + $diagnosticMarker
    [System.IO.File]::WriteAllText(
        $mutantDiagnosticScript,
        $diagnosticSource.Replace($diagnosticMarker, $diagnosticReplacement),
        $strictUtf8
    )
    $diagnosticMutantProcess = Invoke-ProtocolTestProcess -ScriptPath $mutantDiagnosticScript `
        -Arguments @('-ProjectPath', $projectRoot, '-Format', 'Json') -TimeoutMilliseconds 60000
    $diagnosticMutantOutput = $diagnosticMutantProcess.stdout | ConvertFrom-Json -Depth 20
    Assert-ProtocolTest ($diagnosticMutantProcess.exitCode -eq 2) `
        'Diagnostic producer mutant must fail closed with exit 2.'
    Assert-ProtocolTest ($diagnosticMutantOutput.errorCode -eq 'DIAGNOSTIC_INTERNAL_ERROR') `
        'Diagnostic producer mutant must emit only DIAGNOSTIC_INTERNAL_ERROR.'
    Assert-ProtocolTest (-not ($diagnosticMutantOutput.psobject.Properties.Name -contains 'resultCode')) `
        'Diagnostic producer mutant must not leak a partial normal report.'

    $mutantPreflightScript = Join-Path $mutantSkillRoot 'scripts\invoke-preflight.ps1'
    $preflightSource = [System.IO.File]::ReadAllText($mutantPreflightScript, $strictUtf8)
    $preflightMarker = '    [void](Assert-MakerGuardProtocolObject -Surface PREFLIGHT_REPORT -InputObject $report)'
    Assert-ProtocolTest ($preflightSource.Contains($preflightMarker)) `
        'Preflight producer gate marker must exist.'
    $preflightReplacement = "    `$report.readiness = 'READY'" +
        [Environment]::NewLine + $preflightMarker
    [System.IO.File]::WriteAllText(
        $mutantPreflightScript,
        $preflightSource.Replace($preflightMarker, $preflightReplacement),
        $strictUtf8
    )
    $preflightMutantProcess = Invoke-ProtocolTestProcess -ScriptPath $mutantPreflightScript `
        -Arguments @(
            '-ProjectPath', $projectRoot,
            '-ProjectType', 'Unspecified',
            '-TargetPlatform', 'Unspecified',
            '-LineEndingPolicy', 'Unspecified',
            '-Format', 'Json'
        ) -TimeoutMilliseconds 60000
    $preflightMutantOutput = $preflightMutantProcess.stdout | ConvertFrom-Json -Depth 20
    Assert-ProtocolTest ($preflightMutantProcess.exitCode -eq 2) `
        'Preflight producer mutant must fail closed with exit 2.'
    Assert-ProtocolTest ($preflightMutantOutput.errorCode -eq 'PREFLIGHT_INTERNAL_ERROR') `
        'Preflight producer mutant must emit only PREFLIGHT_INTERNAL_ERROR.'
    Assert-ProtocolTest (-not ($preflightMutantOutput.psobject.Properties.Name -contains 'readiness')) `
        'Preflight producer mutant must not leak a partial normal report.'
}
catch {
    [void]$failures.Add(('Protocol contract test threw: {0}' -f $_.Exception.Message))
}
finally {
    $stopwatch.Stop()
    $resolvedTempBase = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    $resolvedTempRoot = [System.IO.Path]::GetFullPath($tempRoot)
    if (
        $resolvedTempRoot.StartsWith($resolvedTempBase, [System.StringComparison]::OrdinalIgnoreCase) -and
        [System.IO.Path]::GetFileName($resolvedTempRoot).StartsWith(
            'MakerGuard-C0a-', [System.StringComparison]::Ordinal
        ) -and
        (Test-Path -LiteralPath $resolvedTempRoot)
    ) {
        Remove-Item -LiteralPath $resolvedTempRoot -Recurse -Force
    }
}

Assert-ProtocolTest ($stopwatch.Elapsed.TotalSeconds -le 120) `
    'Protocol contract test exceeded the 120 second budget.'
$result = [pscustomobject][ordered]@{
    ok = ($failures.Count -eq 0)
    contractVersion = 'V1.9-B1-C0a'
    assertions = $assertionCount
    elapsedMilliseconds = [Math]::Round($stopwatch.Elapsed.TotalMilliseconds)
    failures = @($failures)
}
$output = $result | ConvertTo-Json -Depth 10
if ([System.Text.Encoding]::UTF8.GetByteCount($output) -gt 262144) {
    throw 'PROTOCOL_TEST_OUTPUT_BUDGET_EXCEEDED'
}
Write-Output $output
if ($failures.Count -gt 0) {
    exit 1
}
exit 0
