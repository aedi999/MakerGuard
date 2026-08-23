[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$utf8OutputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8OutputEncoding
$OutputEncoding = $utf8OutputEncoding
$failures = [System.Collections.Generic.List[string]]::new()
$assertionCount = 0
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

function Assert-CW0Test {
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

function Invoke-CW0Process {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments,
        [ValidateRange(1000, 120000)][int]$TimeoutMilliseconds = 60000
    )

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $script:pwshCommand
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $startInfo.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    foreach ($argument in @(
        '-NoLogo', '-NoProfile', '-NonInteractive', '-File', $ScriptPath
    ) + $Arguments) {
        [void]$startInfo.ArgumentList.Add($argument)
    }

    $process = [System.Diagnostics.Process]::new()
    try {
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'CW0_TEST_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            try { $process.Kill($true) } catch { }
            throw 'CW0_TEST_PROCESS_TIMEOUT'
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

function Write-CW0TextFixture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    [System.IO.File]::WriteAllText($Path, $Text, $script:utf8NoBom)
}

function Write-CW0ObjectFixture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Value
    )

    Write-CW0TextFixture -Path $Path -Text (
        $Value | ConvertTo-Json -Depth 100 -Compress
    )
}

function Copy-CW0JsonValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Value)

    return ($Value | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json -Depth 100)
}

function Invoke-CW0Matcher {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [ValidateSet('Json', 'CodexTask')][string]$Format
    )

    return Invoke-CW0Process -ScriptPath $script:matcherPath -Arguments @(
        '-SourceReportPath', $SourcePath,
        '-Format', $Format
    )
}

function Get-CW0MarkerCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$MarkerPrefix
    )

    return [regex]::Matches(
        $Text,
        '(?m)^' + [regex]::Escape($MarkerPrefix)
    ).Count
}

function Get-CW0DelimitedBlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$BeginMarker,
        [Parameter(Mandatory)][string]$EndMarker
    )

    $beginIndex = $Text.IndexOf($BeginMarker, [System.StringComparison]::Ordinal)
    if ($beginIndex -lt 0) {
        return ''
    }
    $endIndex = $Text.IndexOf(
        $EndMarker,
        $beginIndex + $BeginMarker.Length,
        [System.StringComparison]::Ordinal
    )
    if ($endIndex -lt 0) {
        return ''
    }
    return $Text.Substring($beginIndex, ($endIndex + $EndMarker.Length) - $beginIndex)
}

function Get-CW0ListText {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Values = @())

    if (@($Values).Count -eq 0) {
        return 'NONE'
    }
    return @($Values) -join '、'
}

function Get-CW0BooleanText {
    [CmdletBinding()]
    param([Parameter(Mandatory)][bool]$Value)

    if ($Value) { return 'true' }
    return 'false'
}

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$skillRoot = Join-Path $projectRoot 'skills\ship-ai-project-safely'
$scriptRoot = Join-Path $skillRoot 'scripts'
$matcherPath = Join-Path $scriptRoot 'match-resolution-contexts.ps1'
$preflightPath = Join-Path $scriptRoot 'invoke-preflight.ps1'
$diagnosticPath = Join-Path $scriptRoot 'invoke-diagnostics.ps1'
$protocolValidatorPath = Join-Path $scriptRoot 'validate-diagnostic-protocol.ps1'
$script:matcherPath = $matcherPath

$pwsh = Get-Command pwsh.exe -ErrorAction Stop
$script:pwshCommand = $pwsh.Source
Assert-CW0Test -Condition ($PSVersionTable.PSVersion.Major -eq 7) `
    -Message 'CW0 contracts require PowerShell 7.'
Assert-CW0Test -Condition ($pwsh.Version.Major -eq 7) `
    -Message 'CW0 child processes must use PowerShell 7.'

$matcherTokens = $null
$matcherErrors = $null
$matcherAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $matcherPath,
    [ref]$matcherTokens,
    [ref]$matcherErrors
)
$parameterNames = @(
    $matcherAst.ParamBlock.Parameters.Name.VariablePath.UserPath | Sort-Object
)
$matcherText = Get-Content -LiteralPath $matcherPath -Raw -Encoding utf8
Assert-CW0Test -Condition (
    $matcherErrors.Count -eq 0 -and
    (($parameterNames -join ',') -ceq 'Format,SourceReportPath') -and
    $matcherText -cnotmatch '\bProjectPath\b'
) -Message 'CW0 expanded the F0 public entry beyond SourceReportPath and Format.'
Assert-CW0Test -Condition (
    $matcherText.Contains("@('Text', 'Json', 'CodexTask')") -and
    $matcherText.Contains('Get-MakerGuardCodexWindowsTask')
) -Message 'CW0 is not registered as the third deterministic F0 output format.'

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) (
    'MakerGuard-CW0-contract-{0}' -f [Guid]::NewGuid().ToString('N')
)
$fixtureRoot = Join-Path $tempRoot 'empty-project'
$null = New-Item -ItemType Directory -Path $fixtureRoot -Force

try {
    $preflightProcess = Invoke-CW0Process -ScriptPath $preflightPath -Arguments @(
        '-ProjectPath', $fixtureRoot,
        '-ProjectType', 'Generic',
        '-TargetPlatform', 'Windows',
        '-LineEndingPolicy', 'LF',
        '-Format', 'Json'
    )
    $preflightReportPath = Join-Path $tempRoot 'preflight-report.json'
    Write-CW0TextFixture -Path $preflightReportPath `
        -Text $preflightProcess.stdout.TrimEnd("`r", "`n")
    Assert-CW0Test -Condition (
        $preflightProcess.exitCode -in @(0, 1) -and
        [string]::IsNullOrWhiteSpace($preflightProcess.stderr)
    ) -Message 'CW0 could not obtain a real preflight JSON report.'

    $jsonMatch = Invoke-CW0Matcher -SourcePath $preflightReportPath -Format Json
    $matchReport = $jsonMatch.stdout | ConvertFrom-Json -Depth 100
    Assert-CW0Test -Condition (
        $jsonMatch.exitCode -eq 0 -and
        [string]::IsNullOrWhiteSpace($jsonMatch.stderr) -and
        $matchReport.ok -eq $true
    ) -Message 'CW0 baseline F0 JSON match failed.'

    $taskOne = Invoke-CW0Matcher -SourcePath $preflightReportPath -Format CodexTask
    $taskTwo = Invoke-CW0Matcher -SourcePath $preflightReportPath -Format CodexTask
    $taskText = $taskOne.stdout.TrimEnd("`r", "`n")
    Assert-CW0Test -Condition (
        $taskOne.exitCode -eq 0 -and
        $taskTwo.exitCode -eq 0 -and
        [string]::IsNullOrWhiteSpace($taskOne.stderr) -and
        [string]::IsNullOrWhiteSpace($taskTwo.stderr)
    ) -Message 'CW0 CodexTask did not produce clean exit 0 output.'
    Assert-CW0Test -Condition ($taskOne.stdout -ceq $taskTwo.stdout) `
        -Message 'CW0 CodexTask is not byte-deterministic.'
    Assert-CW0Test -Condition (
        $taskText.StartsWith('MAKERGUARD_CODEX_TASK_BEGIN', [System.StringComparison]::Ordinal) -and
        $taskText.EndsWith('MAKERGUARD_CODEX_TASK_END', [System.StringComparison]::Ordinal)
    ) -Message 'CW0 CodexTask framing markers are missing.'
    Assert-CW0Test -Condition (
        [System.Text.Encoding]::UTF8.GetByteCount($taskText) -le 524288
    ) -Message 'CW0 CodexTask exceeds the 512 KiB output budget.'

    foreach ($requiredBoundary in @(
        'handoffVersion: V1.10-B1-CW0',
        'makerGuardExecutionAvailability: NOT_IMPLEMENTED',
        'authorizationStatus: NOT_GRANTED',
        'freshnessStatus: NOT_VERIFIED',
        'executionOrder: NOT_DEFINED',
        'targetCodexExecutionStatus: NOT_STARTED',
        'loop_type: turn-based',
        '最多三轮修改与完整复验',
        'AGENTS.md',
        'PowerShell 7',
        'Get-Command',
        '参数数组',
        '-LiteralPath',
        'UTF-8 无 BOM',
        'LASTEXITCODE',
        '版本化确认稿',
        'MakerGuard 不提供或代替这些具体命令'
    )) {
        Assert-CW0Test -Condition ($taskText.Contains($requiredBoundary)) -Message (
            'CW0 CodexTask omits required boundary: {0}' -f $requiredBoundary
        )
    }

    Assert-CW0Test -Condition (
        -not $taskText.Contains($fixtureRoot) -and
        -not $taskText.Contains($preflightReportPath) -and
        $taskText -cnotmatch '(?i)https?://' -and
        $taskText -cnotmatch '(?m)```(?:powershell|pwsh|cmd|bat|bash|sh)' -and
        $taskText -cnotmatch '(?m)^[A-Za-z]:\\'
    ) -Message 'CW0 CodexTask exposed a path, URL, or copy-ready shell block.'

    Assert-CW0Test -Condition (
        (Get-CW0MarkerCount -Text $taskText -MarkerPrefix 'OCCURRENCE_BEGIN ') -eq
            @($matchReport.sourceOccurrences).Count -and
        (Get-CW0MarkerCount -Text $taskText -MarkerPrefix 'CONTEXT_BEGIN ') -eq
            @($matchReport.matchedContexts).Count -and
        (Get-CW0MarkerCount -Text $taskText -MarkerPrefix 'CODE_DEFINITION_BEGIN ') -eq
            @($matchReport.codeDefinitions).Count -and
        (Get-CW0MarkerCount -Text $taskText -MarkerPrefix 'ACTION_DEFINITION_BEGIN ') -eq
            @($matchReport.actionDefinitions).Count -and
        (Get-CW0MarkerCount -Text $taskText -MarkerPrefix 'TREATMENT_BEGIN ') -eq
            @($matchReport.treatmentDefinitions).Count
    ) -Message 'CW0 CodexTask marker counts do not exactly match the F0 authority sets.'

    foreach ($occurrence in @($matchReport.sourceOccurrences)) {
        $occurrenceKey = '{0}#{1}' -f (
            $occurrence.sourceKind,
            $occurrence.sourceSequence
        )
        $block = Get-CW0DelimitedBlock -Text $taskText `
            -BeginMarker ('OCCURRENCE_BEGIN {0}' -f $occurrenceKey) `
            -EndMarker ('OCCURRENCE_END {0}' -f $occurrenceKey)
        Assert-CW0Test -Condition (
            -not [string]::IsNullOrWhiteSpace($block) -and
            $block.Contains(('- sourceKind: {0}' -f $occurrence.sourceKind)) -and
            $block.Contains(('- sourceSurface: {0}' -f $occurrence.sourceSurface)) -and
            $block.Contains(('- code: {0}' -f $occurrence.code)) -and
            $block.Contains(('- contextId: {0}' -f $occurrence.contextId))
        ) -Message ('CW0 omitted or altered occurrence {0}.' -f $occurrenceKey)
    }

    foreach ($binding in @($matchReport.matchedContexts)) {
        $block = Get-CW0DelimitedBlock -Text $taskText `
            -BeginMarker ('CONTEXT_BEGIN {0}' -f $binding.contextId) `
            -EndMarker ('CONTEXT_END {0}' -f $binding.contextId)
        $expectedEmission = $binding.emissionContext | ConvertTo-Json -Depth 20 -Compress
        $hasExpectedResolution = if (
            $binding.PSObject.Properties.Name -contains 'noActionReason'
        ) {
            $block.Contains(('- noActionReason: {0}' -f $binding.noActionReason))
        }
        else {
            $block.Contains(('- treatmentIds: {0}' -f (
                Get-CW0ListText -Values @($binding.treatmentIds)
            )))
        }
        Assert-CW0Test -Condition (
            -not [string]::IsNullOrWhiteSpace($block) -and
            $block.Contains(('- emissionContext: {0}' -f $expectedEmission)) -and
            $block.Contains(('- effectiveRequirement: {0}' -f $binding.effectiveRequirement)) -and
            $hasExpectedResolution
        ) -Message ('CW0 omitted or altered context {0}.' -f $binding.contextId)
    }

    foreach ($definition in @($matchReport.codeDefinitions)) {
        $codeKey = '{0}/{1}' -f $definition.sourceSurface, $definition.code
        $block = Get-CW0DelimitedBlock -Text $taskText `
            -BeginMarker ('CODE_DEFINITION_BEGIN {0}' -f $codeKey) `
            -EndMarker ('CODE_DEFINITION_END {0}' -f $codeKey)
        Assert-CW0Test -Condition (
            -not [string]::IsNullOrWhiteSpace($block) -and
            $block.Contains(('- categories: {0}' -f (
                Get-CW0ListText -Values @($definition.categories)
            ))) -and
            $block.Contains(('- problemSummary: {0}' -f $definition.problemSummary)) -and
            $block.Contains(('- whyThisHappens: {0}' -f $definition.whyThisHappens))
        ) -Message ('CW0 omitted code explanation {0}.' -f $codeKey)
    }

    foreach ($action in @($matchReport.actionDefinitions)) {
        $block = Get-CW0DelimitedBlock -Text $taskText `
            -BeginMarker ('ACTION_DEFINITION_BEGIN {0}' -f $action.actionId) `
            -EndMarker ('ACTION_DEFINITION_END {0}' -f $action.actionId)
        Assert-CW0Test -Condition (
            -not [string]::IsNullOrWhiteSpace($block) -and
            $block.Contains(('- plainLanguage: {0}' -f $action.plainLanguage)) -and
            $block.Contains(('- treatmentId: {0}' -f $action.treatmentId))
        ) -Message ('CW0 omitted action explanation {0}.' -f $action.actionId)
    }

    foreach ($treatment in @($matchReport.treatmentDefinitions)) {
        $block = Get-CW0DelimitedBlock -Text $taskText `
            -BeginMarker ('TREATMENT_BEGIN {0}' -f $treatment.treatmentId) `
            -EndMarker ('TREATMENT_END {0}' -f $treatment.treatmentId)
        $expectedAppliesTo = $treatment.appliesTo | ConvertTo-Json -Depth 10 -Compress
        $expectedLines = @(
            '- appliesTo: {0}' -f $expectedAppliesTo
            '- title: {0}' -f $treatment.title
            '- developerOutcome: {0}' -f $treatment.developerOutcome
            '- handlingMode: {0}' -f $treatment.handlingMode
            '- futureRiskLevel: {0}' -f $treatment.futureRiskLevel
            '- approvalPolicy: {0}' -f $treatment.approvalPolicy
            '- reversibility: {0}' -f $treatment.reversibility
            '- versionPolicy.mode: {0}' -f $treatment.versionPolicy.mode
            '- versionPolicy.sourcePriority: {0}' -f (
                Get-CW0ListText -Values @($treatment.versionPolicy.sourcePriority)
            )
            '- versionPolicy.onMissingEvidence: {0}' -f $treatment.versionPolicy.onMissingEvidence
            '- versionPolicy.onConflict: {0}' -f $treatment.versionPolicy.onConflict
            '- versionPolicy.crossMajor: {0}' -f $treatment.versionPolicy.crossMajor
            '- versionPolicy.untrustedSource: {0}' -f $treatment.versionPolicy.untrustedSource
            '- versionPolicy.unverifiableCompatibility: {0}' -f $treatment.versionPolicy.unverifiableCompatibility
            '- versionPolicy.allowAutomaticUpgrade: {0}' -f (
                Get-CW0BooleanText -Value $treatment.versionPolicy.allowAutomaticUpgrade
            )
            '- versionPolicy.allowAutomaticDowngrade: {0}' -f (
                Get-CW0BooleanText -Value $treatment.versionPolicy.allowAutomaticDowngrade
            )
            '- versionPolicy.latestAllowed: {0}' -f (
                Get-CW0BooleanText -Value $treatment.versionPolicy.latestAllowed
            )
            '- prerequisiteEvidence: {0}' -f (
                Get-CW0ListText -Values @($treatment.prerequisiteEvidence)
            )
            '- expectedArtifactClasses: {0}' -f (
                Get-CW0ListText -Values @($treatment.expectedArtifactClasses)
            )
            '- verificationIntents: {0}' -f (
                Get-CW0ListText -Values @($treatment.verificationIntents)
            )
            '- rollback: {0}/{1}' -f $treatment.rollback.strategy, $treatment.rollback.evidence
            '- stopConditions: {0}' -f (
                Get-CW0ListText -Values @($treatment.stopConditions)
            )
        )
        if ($treatment.PSObject.Properties.Name -contains 'manualReason') {
            $expectedLines += '- manualReason: {0}' -f $treatment.manualReason
        }
        foreach ($step in @($treatment.steps)) {
            $expectedLines += '- step.{0}: {1}' -f $step.intentId, $step.explanation
        }
        $treatmentComplete = -not [string]::IsNullOrWhiteSpace($block)
        foreach ($expectedLine in $expectedLines) {
            if (-not $block.Contains($expectedLine)) {
                $treatmentComplete = $false
                break
            }
        }
        Assert-CW0Test -Condition $treatmentComplete -Message (
            'CW0 omitted treatment detail for {0}.' -f $treatment.treatmentId
        )
    }

    $diagnosticProcess = Invoke-CW0Process -ScriptPath $diagnosticPath -Arguments @(
        '-ProjectPath', $fixtureRoot,
        '-Format', 'Json'
    )
    $diagnosticObject = $diagnosticProcess.stdout | ConvertFrom-Json -Depth 100
    Assert-CW0Test -Condition (
        $diagnosticProcess.exitCode -in @(0, 1) -and
        [string]::IsNullOrWhiteSpace($diagnosticProcess.stderr)
    ) -Message 'CW0 could not obtain a real diagnostic JSON report.'

    . $protocolValidatorPath
    $zeroDiagnostic = Copy-CW0JsonValue -Value $diagnosticObject
    $zeroDiagnostic.findings = @()
    $zeroDiagnostic.fileAnalysis.issues = @()
    $zeroDiagnostic.fileAnalysis.issueFileCount = 0
    $zeroDiagnostic.fileAnalysis.issuesIncludedCount = 0
    $zeroDiagnostic.shellAnalysis.issues = @()
    $zeroDiagnostic.shellAnalysis.issueFileCount = 0
    $zeroDiagnostic.shellAnalysis.issueCount = 0
    $zeroDiagnostic.shellAnalysis.issuesIncludedCount = 0
    $zeroDiagnostic.resultCode = 'PASS'
    $zeroDiagnostic.summary.errorCount = 0
    $zeroDiagnostic.summary.warningCount = 0
    $zeroDiagnostic.summary.infoCount = 0
    $zeroDiagnostic.summary.overallDisposition = 'CONTINUE'
    [void](Assert-MakerGuardProtocolObject `
        -Surface 'DIAGNOSTIC_REPORT' -InputObject $zeroDiagnostic)
    $zeroPath = Join-Path $tempRoot 'diagnostic-zero.json'
    Write-CW0ObjectFixture -Path $zeroPath -Value $zeroDiagnostic
    $zeroTask = Invoke-CW0Matcher -SourcePath $zeroPath -Format CodexTask
    Assert-CW0Test -Condition (
        $zeroTask.exitCode -eq 0 -and
        $zeroTask.stdout.Contains('ZERO_FINDING:') -and
        (Get-CW0MarkerCount -Text $zeroTask.stdout -MarkerPrefix 'OCCURRENCE_BEGIN ') -eq 0 -and
        (Get-CW0MarkerCount -Text $zeroTask.stdout -MarkerPrefix 'CONTEXT_BEGIN ') -eq 0 -and
        (Get-CW0MarkerCount -Text $zeroTask.stdout -MarkerPrefix 'TREATMENT_BEGIN ') -eq 0
    ) -Message 'CW0 zero-finding handoff invented a repair task or failed.'

    Assert-CW0Test -Condition (@($diagnosticObject.findings).Count -gt 0) `
        -Message 'CW0 real diagnostic fixture unexpectedly has no finding for duplicate/privacy tests.'
    if (@($diagnosticObject.findings).Count -gt 0) {
        $duplicateDiagnostic = Copy-CW0JsonValue -Value $diagnosticObject
        $duplicateDiagnostic.findings = @($diagnosticObject.findings) + @(
            Copy-CW0JsonValue -Value $diagnosticObject.findings[0]
        )
        $duplicateDiagnostic.summary.errorCount = @(
            $duplicateDiagnostic.findings | Where-Object severity -eq 'ERROR'
        ).Count
        $duplicateDiagnostic.summary.warningCount = @(
            $duplicateDiagnostic.findings | Where-Object severity -eq 'WARNING'
        ).Count
        $duplicateDiagnostic.summary.infoCount = @(
            $duplicateDiagnostic.findings | Where-Object severity -eq 'INFO'
        ).Count
        [void](Assert-MakerGuardProtocolObject `
            -Surface 'DIAGNOSTIC_REPORT' -InputObject $duplicateDiagnostic)
        $duplicatePath = Join-Path $tempRoot 'diagnostic-duplicate.json'
        Write-CW0ObjectFixture -Path $duplicatePath -Value $duplicateDiagnostic
        $duplicateJson = Invoke-CW0Matcher -SourcePath $duplicatePath -Format Json
        $duplicateReport = $duplicateJson.stdout | ConvertFrom-Json -Depth 100
        $duplicateTask = Invoke-CW0Matcher -SourcePath $duplicatePath -Format CodexTask
        $duplicatedCode = [string]$diagnosticObject.findings[0].code
        $duplicatedOccurrences = @(
            $duplicateReport.sourceOccurrences | Where-Object code -ceq $duplicatedCode
        )
        Assert-CW0Test -Condition (
            $duplicateTask.exitCode -eq 0 -and
            $duplicatedOccurrences.Count -ge 2 -and
            @($duplicatedOccurrences.contextId | Sort-Object -Unique).Count -eq 1 -and
            (Get-CW0MarkerCount -Text $duplicateTask.stdout -MarkerPrefix 'OCCURRENCE_BEGIN ') -eq
                @($duplicateReport.sourceOccurrences).Count -and
            (Get-CW0MarkerCount -Text $duplicateTask.stdout -MarkerPrefix 'CONTEXT_BEGIN ') -eq
                @($duplicateReport.matchedContexts).Count
        ) -Message 'CW0 did not preserve duplicate occurrence count while reusing context.'

        $privateMarker = 'PRIVATE_SOURCE_TEXT_MUST_NOT_ESCAPE_CW0_7A91'
        $privateDiagnostic = Copy-CW0JsonValue -Value $diagnosticObject
        $privateDiagnostic.findings[0].title = $privateMarker
        $privateDiagnostic.findings[0].explanation = $privateMarker
        $privateDiagnostic.findings[0].safeAction = $privateMarker
        $privateDiagnostic.findings[0].evidence = @($privateMarker)
        [void](Assert-MakerGuardProtocolObject `
            -Surface 'DIAGNOSTIC_REPORT' -InputObject $privateDiagnostic)
        $privatePath = Join-Path $tempRoot 'diagnostic-private.json'
        Write-CW0ObjectFixture -Path $privatePath -Value $privateDiagnostic
        $privateTask = Invoke-CW0Matcher -SourcePath $privatePath -Format CodexTask
        Assert-CW0Test -Condition (
            $privateTask.exitCode -eq 0 -and
            -not $privateTask.stdout.Contains($privateMarker) -and
            -not $privateTask.stdout.Contains($fixtureRoot)
        ) -Message 'CW0 copied untrusted source prose or a project path into the handoff.'
    }

    $invalidTask = Invoke-CW0Process -ScriptPath $matcherPath -Arguments @(
        '-SourceReportPath', 'relative-report.json',
        '-Format', 'CodexTask'
    )
    Assert-CW0Test -Condition (
        $invalidTask.exitCode -eq 2 -and
        $invalidTask.stdout.Contains('MATCH_SOURCE_PATH_INVALID') -and
        -not $invalidTask.stdout.Contains('MAKERGUARD_CODEX_TASK_BEGIN') -and
        [string]::IsNullOrWhiteSpace($invalidTask.stderr)
    ) -Message 'CW0 invalid input produced a partial Codex task or wrong exit behavior.'
}
finally {
    $resolvedTempRoot = [System.IO.Path]::GetFullPath($tempRoot)
    $systemTempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if (
        $resolvedTempRoot.StartsWith(
            $systemTempRoot,
            [System.StringComparison]::OrdinalIgnoreCase
        ) -and
        [System.IO.Path]::GetFileName($resolvedTempRoot).StartsWith(
            'MakerGuard-CW0-contract-',
            [System.StringComparison]::Ordinal
        ) -and
        (Test-Path -LiteralPath $resolvedTempRoot)
    ) {
        Remove-Item -LiteralPath $resolvedTempRoot -Recurse -Force
    }
}

$stopwatch.Stop()
Assert-CW0Test -Condition ($stopwatch.Elapsed.TotalSeconds -le 600) `
    -Message 'CW0 contract test exceeded the 600 second budget.'

$result = [pscustomobject][ordered]@{
    ok = ($failures.Count -eq 0)
    contractVersion = 'V1.10-B1-CW0'
    outputFormat = 'CodexTask'
    assertionCount = $assertionCount
    elapsedMilliseconds = [Math]::Round($stopwatch.Elapsed.TotalMilliseconds)
    failureCount = $failures.Count
    failures = @($failures)
}
$result | ConvertTo-Json -Depth 10
if ($failures.Count -gt 0) {
    exit 1
}
exit 0
