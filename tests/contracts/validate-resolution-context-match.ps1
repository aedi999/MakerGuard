[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$failures = [System.Collections.Generic.List[string]]::new()
$assertionCount = 0
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Assert-F0Test {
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

function Copy-F0JsonValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Value)

    return ($Value | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json -Depth 100)
}

function Invoke-F0Process {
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
            throw 'F0_TEST_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            try { $process.Kill($true) } catch { }
            throw 'F0_TEST_PROCESS_TIMEOUT'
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

function Write-F0TextFixture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    [System.IO.File]::WriteAllText($Path, $Text, $script:utf8NoBom)
}

function Write-F0ObjectFixture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Value
    )

    Write-F0TextFixture -Path $Path -Text (
        $Value | ConvertTo-Json -Depth 100 -Compress
    )
}

function Invoke-F0Matcher {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [ValidateSet('Text', 'Json')][string]$Format = 'Json'
    )

    return Invoke-F0Process -ScriptPath $script:matcherPath -Arguments @(
        '-SourceReportPath', $SourcePath,
        '-Format', $Format
    )
}

function Get-F0ErrorCode {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ProcessResult)

    try {
        return [string](
            $ProcessResult.stdout | ConvertFrom-Json -Depth 20
        ).errorCode
    }
    catch {
        return ''
    }
}

function Test-F0ReportRejected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)]$SourceAsset,
        [Parameter(Mandatory)]$Context
    )

    try {
        [void](Assert-MakerGuardResolutionContextMatchReport `
            -Report $Report -SourceAsset $SourceAsset -Context $Context)
        return $false
    }
    catch {
        return $true
    }
}

function Get-F0FileSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Paths)

    $snapshot = @{}
    foreach ($path in $Paths) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $snapshot[$item.FullName] = [pscustomobject][ordered]@{
            length = $item.Length
            lastWriteTimeUtc = $item.LastWriteTimeUtc.Ticks
            sha256 = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
        }
    }
    return $snapshot
}

function Get-F0IndependentSelectionId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReportSha256,
        [Parameter(Mandatory)][string]$RegistrySha256,
        [Parameter(Mandatory)][string]$CatalogSha256
    )

    $stream = [System.IO.MemoryStream]::new()
    try {
        foreach ($value in @(
            'V1.9-B1-F0', $ReportSha256, $RegistrySha256, $CatalogSha256
        )) {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($value)
            [byte[]]$length = @(
                [byte](($bytes.Length -shr 24) -band 0xff),
                [byte](($bytes.Length -shr 16) -band 0xff),
                [byte](($bytes.Length -shr 8) -band 0xff),
                [byte]($bytes.Length -band 0xff)
            )
            $stream.Write($length, 0, $length.Length)
            $stream.Write($bytes, 0, $bytes.Length)
        }
        return 'MATCH_{0}' -f [Convert]::ToHexString(
            [System.Security.Cryptography.SHA256]::HashData($stream.ToArray())
        )
    }
    finally {
        $stream.Dispose()
    }
}

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$skillRoot = Join-Path $projectRoot 'skills\ship-ai-project-safely'
$assetRoot = Join-Path $skillRoot 'assets'
$scriptRoot = Join-Path $skillRoot 'scripts'
$validatorPath = Join-Path $scriptRoot 'validate-resolution-context-match.ps1'
$matcherPath = Join-Path $scriptRoot 'match-resolution-contexts.ps1'
$preflightPath = Join-Path $scriptRoot 'invoke-preflight.ps1'
$diagnosticPath = Join-Path $scriptRoot 'invoke-diagnostics.ps1'
$reportSchemaPath = Join-Path $assetRoot 'resolution-context-match-report.schema.json'
$registryPath = Join-Path $assetRoot 'diagnostic-registry.v1.json'
$catalogPath = Join-Path $assetRoot 'resolution-catalog.v1.json'
$script:matcherPath = $matcherPath

$pwsh = Get-Command pwsh.exe -ErrorAction Stop
$script:pwshCommand = $pwsh.Source
Assert-F0Test -Condition ($PSVersionTable.PSVersion.Major -eq 7) `
    -Message 'F0 contracts require PowerShell 7.'
Assert-F0Test -Condition ($pwsh.Version.Major -eq 7) `
    -Message 'F0 child processes must use PowerShell 7.'

$snapshotPaths = @(
    $reportSchemaPath,
    $registryPath,
    (Join-Path $assetRoot 'diagnostic-registry.schema.json'),
    (Join-Path $assetRoot 'diagnostic-invocation-error.schema.json'),
    (Join-Path $assetRoot 'preflight-report.schema.json'),
    (Join-Path $assetRoot 'diagnostic-report.schema.json'),
    $catalogPath,
    (Join-Path $assetRoot 'resolution-catalog.schema.json'),
    (Join-Path $assetRoot 'resolution-guidance-report.schema.json'),
    (Join-Path $scriptRoot 'validate-diagnostic-protocol.ps1'),
    (Join-Path $scriptRoot 'validate-resolution-catalog.ps1'),
    $validatorPath,
    $matcherPath,
    $preflightPath,
    $diagnosticPath,
    $PSCommandPath
)
$beforeSnapshot = Get-F0FileSnapshot -Paths $snapshotPaths

. $validatorPath
$reportSchemaAsset = Get-MakerGuardMatchJsonAsset `
    -Path $reportSchemaPath -MaxBytes 262144
$context = Get-MakerGuardResolutionMatchContext `
    -ReportSchemaAsset $reportSchemaAsset

Assert-F0Test -Condition (
    $context.registry.emissionContexts.Count -eq 269 -and
    $context.catalog.contextBindings.Count -eq 269 -and
    $context.catalog.codeExplanations.Count -eq 218 -and
    $context.catalog.actionExplanations.Count -eq 30
) -Message 'F0 did not load the exact 269/218/30 C0a/C0b formal sets.'
Assert-F0Test -Condition (
    (Get-Item -LiteralPath $reportSchemaPath).Length -le 262144 -and
    $context.assetBytes -le 2097152
) -Message 'F0 trusted assets exceed their individual or aggregate budgets.'

$matcherTokens = $null
$matcherErrors = $null
$matcherAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $matcherPath,
    [ref]$matcherTokens,
    [ref]$matcherErrors
)
$validatorTokens = $null
$validatorErrors = $null
$validatorAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $validatorPath,
    [ref]$validatorTokens,
    [ref]$validatorErrors
)
$parameterNames = @(
    $matcherAst.ParamBlock.Parameters.Name.VariablePath.UserPath | Sort-Object
)
$matcherText = Get-Content -LiteralPath $matcherPath -Raw -Encoding utf8
Assert-F0Test -Condition (
    $matcherErrors.Count -eq 0 -and
    $validatorErrors.Count -eq 0 -and
    (($parameterNames -join ',') -ceq 'Format,SourceReportPath') -and
    $matcherText -cnotmatch '\bProjectPath\b'
) -Message 'F0 public entry accepts more than SourceReportPath and Format.'

$forbiddenCommands = [System.Collections.Generic.HashSet[string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
)
foreach ($name in @(
    'Invoke-Expression', 'Invoke-WebRequest', 'Invoke-RestMethod',
    'Start-Process', 'New-Item', 'Set-Content', 'Add-Content', 'Out-File',
    'Remove-Item', 'Move-Item', 'Copy-Item', 'curl', 'curl.exe', 'git',
    'npm', 'node', 'python', 'powershell', 'pwsh'
)) {
    [void]$forbiddenCommands.Add($name)
}
foreach ($ast in @($matcherAst, $validatorAst)) {
    $badCommands = @(
        $ast.FindAll({
            param($node)
            if ($node -isnot [System.Management.Automation.Language.CommandAst]) {
                return $false
            }
            $commandName = $node.GetCommandName()
            return (
                -not [string]::IsNullOrWhiteSpace($commandName) -and
                $forbiddenCommands.Contains($commandName)
            )
        }, $true)
    )
    Assert-F0Test -Condition ($badCommands.Count -eq 0) `
        -Message 'F0 production code contains a network, execution or mutation command.'
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) (
    'MakerGuard-F0-contract-{0}' -f [Guid]::NewGuid().ToString('N')
)
$fixtureRoot = Join-Path $tempRoot 'empty-project'
$null = New-Item -ItemType Directory -Path $fixtureRoot -Force

try {
    $specifiedPreflightProcess = Invoke-F0Process -ScriptPath $preflightPath -Arguments @(
        '-ProjectPath', $fixtureRoot,
        '-ProjectType', 'Generic',
        '-TargetPlatform', 'Windows',
        '-LineEndingPolicy', 'LF',
        '-Format', 'Json'
    )
    $specifiedPreflightPath = Join-Path $tempRoot 'preflight-specified.json'
    Write-F0TextFixture -Path $specifiedPreflightPath `
        -Text $specifiedPreflightProcess.stdout.TrimEnd("`r", "`n")
    Assert-F0Test -Condition (
        $specifiedPreflightProcess.exitCode -in @(0, 1) -and
        [string]::IsNullOrWhiteSpace($specifiedPreflightProcess.stderr)
    ) -Message 'Real preflight producer did not return a clean JSON report.'

    $diagnosticProcess = Invoke-F0Process -ScriptPath $diagnosticPath -Arguments @(
        '-ProjectPath', $fixtureRoot,
        '-Format', 'Json'
    )
    $diagnosticReportPath = Join-Path $tempRoot 'diagnostic.json'
    Write-F0TextFixture -Path $diagnosticReportPath `
        -Text $diagnosticProcess.stdout.TrimEnd("`r", "`n")
    Assert-F0Test -Condition (
        $diagnosticProcess.exitCode -in @(0, 1) -and
        [string]::IsNullOrWhiteSpace($diagnosticProcess.stderr)
    ) -Message 'Real diagnostic producer did not return a clean JSON report.'

    $missingProjectPath = Join-Path $tempRoot 'missing-project'
    $preflightErrorProcess = Invoke-F0Process -ScriptPath $preflightPath -Arguments @(
        '-ProjectPath', $missingProjectPath,
        '-Format', 'Json'
    )
    $preflightErrorPath = Join-Path $tempRoot 'preflight-error.json'
    Write-F0TextFixture -Path $preflightErrorPath `
        -Text $preflightErrorProcess.stdout.TrimEnd("`r", "`n")
    Assert-F0Test -Condition (
        $preflightErrorProcess.exitCode -eq 2 -and
        [string]::IsNullOrWhiteSpace($preflightErrorProcess.stderr)
    ) -Message 'Real preflight invocation error was not produced as JSON.'

    $diagnosticErrorProcess = Invoke-F0Process -ScriptPath $diagnosticPath -Arguments @(
        '-ProjectPath', $missingProjectPath,
        '-Format', 'Json'
    )
    $diagnosticErrorPath = Join-Path $tempRoot 'diagnostic-error.json'
    Write-F0TextFixture -Path $diagnosticErrorPath `
        -Text $diagnosticErrorProcess.stdout.TrimEnd("`r", "`n")
    Assert-F0Test -Condition (
        $diagnosticErrorProcess.exitCode -eq 2 -and
        [string]::IsNullOrWhiteSpace($diagnosticErrorProcess.stderr)
    ) -Message 'Real diagnostic invocation error was not produced as JSON.'

    $realCases = [ordered]@{
        PREFLIGHT_REPORT = $specifiedPreflightPath
        DIAGNOSTIC_REPORT = $diagnosticReportPath
        PREFLIGHT_INVOCATION_ERROR = $preflightErrorPath
        DIAGNOSTIC_INVOCATION_ERROR = $diagnosticErrorPath
    }
    $realReports = @{}
    foreach ($sourceKind in $realCases.Keys) {
        $process = Invoke-F0Matcher -SourcePath $realCases[$sourceKind]
        $parsed = $process.stdout | ConvertFrom-Json -Depth 100
        $realReports[$sourceKind] = $parsed
        Assert-F0Test -Condition (
            $process.exitCode -eq 0 -and
            [string]::IsNullOrWhiteSpace($process.stderr) -and
            $parsed.ok -eq $true -and
            $parsed.source.kind -ceq $sourceKind -and
            $parsed.matchStatus -ceq 'REPORT_CONTEXTS_MATCHED' -and
            $parsed.executionAvailability -ceq 'NOT_IMPLEMENTED' -and
            $parsed.authorizationStatus -ceq 'NOT_GRANTED' -and
            $parsed.freshnessStatus -ceq 'NOT_VERIFIED' -and
            $parsed.executionOrder -ceq 'NOT_DEFINED'
        ) -Message ('Real F0 source kind failed: {0}' -f $sourceKind)
    }

    $preflightReport = $realReports.PREFLIGHT_REPORT
    $checkActionPair = @(
        $preflightReport.sourceOccurrences | Where-Object {
            $_.code -ceq 'GIT_MULTIPLE_CANDIDATES'
        }
    )
    # The real producer only emits GIT_MULTIPLE_CANDIDATES when the host has
    # two or more git command candidates, so this assertion is conditional on
    # the host environment and must not fail on single-git machines.
    Assert-F0Test -Condition ($checkActionPair.Count -in @(0, 2)) -Message (
        'Real preflight produced a partial GIT_MULTIPLE_CANDIDATES check/action pair.'
    )
    if ($checkActionPair.Count -eq 2) {
        Assert-F0Test -Condition (
            @($checkActionPair.sourceKind | Sort-Object -Unique).Count -eq 2 -and
            @($checkActionPair.contextId | Sort-Object -Unique).Count -eq 2
        ) -Message 'F0 collapsed one preflight code emitted by both a check and an action.'
    }

    # Deterministic same-code check+action scenario, independent of the host:
    # build a valid preflight report from the registry tuples themselves so F0
    # must keep the check occurrence and the action occurrence separate.
    $gitMultiCheck = @($context.registry.emissionContexts | Where-Object {
        $_.kind -ceq 'PREFLIGHT_CHECK' -and
        $_.code -ceq 'GIT_MULTIPLE_CANDIDATES'
    })
    Assert-F0Test -Condition ($gitMultiCheck.Count -eq 1) -Message (
        'Registry must define exactly one PREFLIGHT_CHECK GIT_MULTIPLE_CANDIDATES context.'
    )
    $syntheticPlan = [System.Collections.Generic.List[object]]::new()
    $syntheticSequence = 1
    foreach ($linkedAction in @($gitMultiCheck[0].linkedActions)) {
        [void]$syntheticPlan.Add([ordered]@{
            sequence = $syntheticSequence
            actionId = [string]$linkedAction.actionId
            category = [string]$linkedAction.category
            requirement = [string]$linkedAction.requirement
            reasonCode = [string]$linkedAction.actionReasonCode
            artifact = [string]$linkedAction.artifact
        })
        $syntheticSequence++
    }
    $syntheticSummary = [ordered]@{
        passCount = 0
        actionRequiredCount = 0
        decisionRequiredCount = 0
        blockedCount = 0
        notApplicableCount = 0
        guidanceCount = 0
    }
    $syntheticStatusProperty = @{
        PASS = 'passCount'
        ACTION_REQUIRED = 'actionRequiredCount'
        DECISION_REQUIRED = 'decisionRequiredCount'
        BLOCKED = 'blockedCount'
        NOT_APPLICABLE = 'notApplicableCount'
        GUIDANCE = 'guidanceCount'
    }[[string]$gitMultiCheck[0].reportStatus]
    $syntheticSummary[[string]$syntheticStatusProperty] = 1
    $syntheticRequiredActions = @(
        $syntheticPlan | Where-Object requirement -ceq 'REQUIRED'
    ).Count
    $syntheticGuidanceActions = @(
        $syntheticPlan | Where-Object requirement -ceq 'GUIDANCE'
    ).Count
    $syntheticReadiness = if ($syntheticSummary.blockedCount -gt 0) {
        'BLOCKED'
    }
    elseif ($syntheticSummary.decisionRequiredCount -gt 0) {
        'DECISIONS_REQUIRED'
    }
    elseif ($syntheticSummary.actionRequiredCount -gt 0) {
        'ACTIONS_REQUIRED'
    }
    else {
        'READY'
    }
    $syntheticDisposition = if ($syntheticReadiness -ceq 'READY') {
        'CONTINUE'
    }
    else {
        'HOLD'
    }
    $syntheticReport = [ordered]@{
        schemaVersion = '1.0.0'
        preflightVersion = 'V1.8-B1-R0'
        ok = $true
        generatedAt = '2026-01-01T00:00:00.000Z'
        mode = 'READ_ONLY'
        inputs = [ordered]@{
            projectType = 'Generic'
            targetPlatform = 'Windows'
            lineEndingPolicy = 'LF'
        }
        project = [ordered]@{
            pathKind = 'LOCAL_DIRECTORY'
            pathFingerprint = ([string]('a' * 64))
            containsNonAscii = $false
        }
        environment = [ordered]@{
            platform = 'WINDOWS'
            powershell = [ordered]@{
                edition = 'Core'
                version = '7.0.0'
                supported = $true
            }
            tools = @([ordered]@{
                name = 'git'
                status = 'FOUND'
                candidateCount = 2
                versionStatus = 'SKIP'
                version = $null
            })
        }
        configuration = [ordered]@{
            editorConfig = [ordered]@{
                fileStatus = 'MISSING'
                root = 'NOT_CHECKED'
                charset = 'NOT_CHECKED'
                lineEnding = 'NOT_CHECKED'
                finalNewline = 'NOT_CHECKED'
            }
            gitAttributes = [ordered]@{
                fileStatus = 'MISSING'
                expectedEol = 'UNSPECIFIED'
                canonicalRule = 'NOT_CHECKED'
            }
        }
        dependencies = [ordered]@{
            applicable = $false
            packageJsonStatus = 'NOT_CHECKED'
            declaredPackageManager = 'NOT_CHECKED'
            effectivePackageManager = 'NOT_CHECKED'
            lockfileStatus = 'NOT_APPLICABLE'
            directDeclaredCount = 0
            nodeModulesStatus = 'NOT_REQUIRED'
            nodeEngineStatus = 'NOT_CHECKED'
        }
        readiness = $syntheticReadiness
        overallDisposition = $syntheticDisposition
        checks = @([ordered]@{
            id = [string]$gitMultiCheck[0].checkId
            category = [string]$gitMultiCheck[0].category
            status = [string]$gitMultiCheck[0].reportStatus
            reasonCode = [string]$gitMultiCheck[0].code
        })
        preparationPlan = @($syntheticPlan)
        summary = [ordered]@{
            passCount = $syntheticSummary.passCount
            actionRequiredCount = $syntheticSummary.actionRequiredCount
            decisionRequiredCount = $syntheticSummary.decisionRequiredCount
            blockedCount = $syntheticSummary.blockedCount
            notApplicableCount = $syntheticSummary.notApplicableCount
            guidanceCount = $syntheticSummary.guidanceCount
            requiredActionCount = $syntheticRequiredActions
            guidanceActionCount = $syntheticGuidanceActions
        }
        limitations = @(
            'ROOT_CONFIG_ONLY'
            'NO_PROJECT_CODE_EXECUTION'
            'NO_PACKAGE_SCRIPT_PARSING'
            'NO_FULL_EDITORCONFIG_OVERRIDE_PROOF'
            'NO_FULL_GITATTRIBUTES_OVERRIDE_PROOF'
        )
        safety = [ordered]@{
            isolationMode = 'TRUSTED_LOCAL_NO_OS_SANDBOX'
            versionProcessEnvironment = 'ALLOWLISTED_NONSECRET'
            trustedToolVersionProbeRequested = $true
            networkOperationRequested = $false
            dependencyInstallRequested = $false
            projectCodeExecutionRequested = $false
            sensitiveFileReadRequested = $false
            projectFileWriteRequested = $false
            projectFileContentEmitted = $false
            absoluteProjectPathEmitted = $false
        }
    }
    $syntheticPreflightPath = Join-Path $tempRoot 'preflight-same-code-synthetic.json'
    Write-F0ObjectFixture -Path $syntheticPreflightPath -Value $syntheticReport
    $syntheticProcess = Invoke-F0Matcher -SourcePath $syntheticPreflightPath
    Assert-F0Test -Condition (
        $syntheticProcess.exitCode -eq 0 -and
        [string]::IsNullOrWhiteSpace($syntheticProcess.stderr)
    ) -Message 'F0 rejected the synthetic same-code check+action preflight report.'
    $syntheticParsed = $syntheticProcess.stdout | ConvertFrom-Json -Depth 100
    $syntheticPair = @(
        $syntheticParsed.sourceOccurrences | Where-Object {
            $_.code -ceq 'GIT_MULTIPLE_CANDIDATES'
        }
    )
    Assert-F0Test -Condition (
        $syntheticPair.Count -eq 2 -and
        @($syntheticPair.sourceKind | Sort-Object -Unique).Count -eq 2 -and
        @($syntheticPair.contextId | Sort-Object -Unique).Count -eq 2
    ) -Message 'F0 collapsed one preflight code emitted by both a check and an action.'

    $sourceHash = (
        Get-FileHash -LiteralPath $specifiedPreflightPath -Algorithm SHA256
    ).Hash.ToLowerInvariant()
    $independentSelectionId = Get-F0IndependentSelectionId `
        -ReportSha256 $sourceHash `
        -RegistrySha256 $preflightReport.source.registrySha256 `
        -CatalogSha256 $preflightReport.source.catalogSha256
    Assert-F0Test -Condition (
        $preflightReport.source.reportSha256 -ceq $sourceHash -and
        $preflightReport.selectionId -ceq $independentSelectionId
    ) -Message 'F0 report hash or length-prefixed selectionId is not exact.'

    $repeatOne = Invoke-F0Matcher -SourcePath $specifiedPreflightPath
    $repeatTwo = Invoke-F0Matcher -SourcePath $specifiedPreflightPath
    Assert-F0Test -Condition (
        $repeatOne.exitCode -eq 0 -and
        $repeatTwo.exitCode -eq 0 -and
        $repeatOne.stdout -ceq $repeatTwo.stdout
    ) -Message 'F0 identical report matching is not byte-deterministic.'

    $textProcess = Invoke-F0Matcher `
        -SourcePath $specifiedPreflightPath -Format Text
    Assert-F0Test -Condition ($textProcess.exitCode -eq 0) `
        -Message 'F0 Text output did not return exit 0.'
    Assert-F0Test -Condition ([string]::IsNullOrWhiteSpace($textProcess.stderr)) `
        -Message 'F0 Text output wrote to stderr.'
    Assert-F0Test -Condition (
        $textProcess.stdout.Contains('哈希只绑定本次报告字节，不能证明报告来源身份')
    ) -Message 'F0 Text output omits the source-authenticity warning.'
    Assert-F0Test -Condition (
        $textProcess.stdout.Contains('不排序、不推荐处置方案')
    ) -Message 'F0 Text output implies treatment ranking or recommendation.'
    Assert-F0Test -Condition (
        $textProcess.stdout.Contains('executionAvailability=NOT_IMPLEMENTED')
    ) -Message 'F0 Text output omits the execution-unavailable boundary.'
    Assert-F0Test -Condition (
        -not $textProcess.stdout.Contains($fixtureRoot)
    ) -Message 'F0 Text output exposed the source project path.'

    $unspecifiedProcess = Invoke-F0Process -ScriptPath $preflightPath -Arguments @(
        '-ProjectPath', $fixtureRoot,
        '-Format', 'Json'
    )
    $unspecifiedPath = Join-Path $tempRoot 'preflight-unspecified.json'
    Write-F0TextFixture -Path $unspecifiedPath `
        -Text $unspecifiedProcess.stdout.TrimEnd("`r", "`n")
    $unspecifiedMatch = Invoke-F0Matcher -SourcePath $unspecifiedPath
    $unspecifiedReport = $unspecifiedMatch.stdout | ConvertFrom-Json -Depth 100

    $internalError = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        preflightVersion = 'V1.8-B1-R0'
        ok = $false
        errorCode = 'PREFLIGHT_INTERNAL_ERROR'
    }
    $internalErrorPath = Join-Path $tempRoot 'preflight-internal-error.json'
    Write-F0ObjectFixture -Path $internalErrorPath -Value $internalError
    $internalMatch = Invoke-F0Matcher -SourcePath $internalErrorPath
    $internalReport = $internalMatch.stdout | ConvertFrom-Json -Depth 100

    $modeSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($candidate in @(
        $preflightReport,
        $realReports.DIAGNOSTIC_REPORT,
        $unspecifiedReport,
        $internalReport
    )) {
        foreach ($treatment in @($candidate.treatmentDefinitions)) {
            [void]$modeSet.Add([string]$treatment.handlingMode)
        }
    }
    foreach ($mode in @(
        'USER_DECISION_REQUIRED', 'MANUAL_REQUIRED',
        'AUTOMATION_CANDIDATE', 'UNSUPPORTED'
    )) {
        Assert-F0Test -Condition ($modeSet.Contains($mode)) `
            -Message ('F0 did not preserve handling mode: {0}' -f $mode)
    }
    Assert-F0Test -Condition (
        $internalMatch.exitCode -eq 0 -and
        @($internalReport.treatmentDefinitions | Where-Object {
            $_.handlingMode -ceq 'UNSUPPORTED'
        }).Count -gt 0
    ) -Message 'A known unsupported source context did not remain a successful match.'

    $requirementSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($candidate in @($preflightReport, $realReports.DIAGNOSTIC_REPORT)) {
        foreach ($binding in @($candidate.matchedContexts)) {
            [void]$requirementSet.Add([string]$binding.effectiveRequirement)
        }
    }
    foreach ($requirement in @('NONE', 'OPTIONAL', 'REQUIRED')) {
        Assert-F0Test -Condition ($requirementSet.Contains($requirement)) `
            -Message ('F0 did not preserve requirement: {0}' -f $requirement)
    }

    $diagnosticObject = Get-Content -LiteralPath $diagnosticReportPath `
        -Raw -Encoding utf8 | ConvertFrom-Json -Depth 100
    $zeroDiagnostic = Copy-F0JsonValue -Value $diagnosticObject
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
    Write-F0ObjectFixture -Path $zeroPath -Value $zeroDiagnostic
    $zeroMatch = Invoke-F0Matcher -SourcePath $zeroPath
    $zeroReport = $zeroMatch.stdout | ConvertFrom-Json -Depth 100
    Assert-F0Test -Condition (
        $zeroMatch.exitCode -eq 0 -and
        $zeroReport.overallRequirement -ceq 'NONE' -and
        @($zeroReport.sourceOccurrences).Count -eq 0 -and
        @($zeroReport.matchedContexts).Count -eq 0 -and
        @($zeroReport.codeDefinitions).Count -eq 0 -and
        @($zeroReport.treatmentDefinitions).Count -eq 0 -and
        $zeroReport.summary.sourceOccurrenceCount -eq 0
    ) -Message 'A valid zero-finding diagnostic report did not match as no-action success.'

    $duplicateDiagnostic = Copy-F0JsonValue -Value $diagnosticObject
    $duplicateDiagnostic.findings = @($diagnosticObject.findings) + @(
        Copy-F0JsonValue -Value $diagnosticObject.findings[0]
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
    Write-F0ObjectFixture -Path $duplicatePath -Value $duplicateDiagnostic
    $duplicateMatch = Invoke-F0Matcher -SourcePath $duplicatePath
    $duplicateReport = $duplicateMatch.stdout | ConvertFrom-Json -Depth 100
    $duplicatedCode = [string]$diagnosticObject.findings[0].code
    $duplicatedOccurrences = @(
        $duplicateReport.sourceOccurrences | Where-Object code -ceq $duplicatedCode
    )
    Assert-F0Test -Condition (
        $duplicateMatch.exitCode -eq 0 -and
        $duplicateReport.summary.sourceOccurrenceCount -eq @($duplicateDiagnostic.findings).Count -and
        $duplicatedOccurrences.Count -ge 2 -and
        @($duplicatedOccurrences.contextId | Sort-Object -Unique).Count -eq 1 -and
        $duplicateReport.summary.uniqueContextCount -lt
            $duplicateReport.summary.sourceOccurrenceCount
    ) -Message 'F0 deduplicated diagnostic occurrences instead of only reusing contextId.'

    $privateMarker = 'PRIVATE_SOURCE_TEXT_MUST_NOT_ESCAPE_9F3A'
    $privateDiagnostic = Copy-F0JsonValue -Value $diagnosticObject
    $privateDiagnostic.findings[0].title = $privateMarker
    $privateDiagnostic.findings[0].explanation = $privateMarker
    $privateDiagnostic.findings[0].safeAction = $privateMarker
    $privateDiagnostic.findings[0].evidence = @($privateMarker)
    [void](Assert-MakerGuardProtocolObject `
        -Surface 'DIAGNOSTIC_REPORT' -InputObject $privateDiagnostic)
    $privatePath = Join-Path $tempRoot 'diagnostic-private-text.json'
    Write-F0ObjectFixture -Path $privatePath -Value $privateDiagnostic
    $privateMatch = Invoke-F0Matcher -SourcePath $privatePath
    Assert-F0Test -Condition (
        $privateMatch.exitCode -eq 0 -and
        -not $privateMatch.stdout.Contains($privateMarker) -and
        -not $privateMatch.stdout.Contains($fixtureRoot)
    ) -Message 'F0 copied untrusted source prose or a project path into its report.'

    $specifiedSourceAsset = Get-MakerGuardMatchSourceReportAsset `
        -Path $specifiedPreflightPath
    $validReport = New-MakerGuardResolutionContextMatchReport `
        -SourceAsset $specifiedSourceAsset -Context $context

    $missingOccurrence = Copy-F0JsonValue -Value $validReport
    $missingOccurrence.sourceOccurrences = @($missingOccurrence.sourceOccurrences | Select-Object -Skip 1)
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $missingOccurrence -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted a missing source occurrence.'

    $forgedContext = Copy-F0JsonValue -Value $validReport
    $forgedContext.matchedContexts[0].contextId = 'CTX_' + ('A' * 64)
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $forgedContext -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted a forged contextId.'

    $extraContext = Copy-F0JsonValue -Value $validReport
    $extraContext.matchedContexts += Copy-F0JsonValue `
        -Value $validReport.matchedContexts[0]
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $extraContext -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted an extra matched context.'

    $wrongCompositeCode = Copy-F0JsonValue -Value $validReport
    $wrongCompositeCode.codeDefinitions[0].sourceSurface = 'DIAGNOSTIC_CODE'
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $wrongCompositeCode -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate ignored the sourceSurface/code composite key.'

    $droppedTreatment = Copy-F0JsonValue -Value $validReport
    $droppedTreatment.treatmentDefinitions = @(
        $droppedTreatment.treatmentDefinitions | Select-Object -Skip 1
    )
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $droppedTreatment -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted a dropped treatment definition.'

    $extraAction = Copy-F0JsonValue -Value $validReport
    $extraAction.actionDefinitions += Copy-F0JsonValue `
        -Value $context.catalog.actionExplanations[0]
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $extraAction -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted an unreferenced action definition.'

    $wrongSummary = Copy-F0JsonValue -Value $validReport
    $wrongSummary.summary.sourceOccurrenceCount++
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $wrongSummary -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted forged summary counts.'

    $wrongHash = Copy-F0JsonValue -Value $validReport
    $wrongHash.source.reportSha256 = '0' * 64
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $wrongHash -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted a forged source hash.'

    foreach ($propertyMutation in @(
        @{ name = 'executionAvailability'; value = 'AVAILABLE' },
        @{ name = 'authorizationStatus'; value = 'GRANTED' },
        @{ name = 'freshnessStatus'; value = 'VERIFIED' },
        @{ name = 'executionOrder'; value = 'RANKED' }
    )) {
        $mutant = Copy-F0JsonValue -Value $validReport
        $mutant.($propertyMutation.name) = $propertyMutation.value
        Assert-F0Test -Condition (Test-F0ReportRejected `
            -Report $mutant -SourceAsset $specifiedSourceAsset -Context $context) `
            -Message ('F0 report gate accepted forbidden authority: {0}' -f $propertyMutation.name)
    }

    $rankedMutant = Copy-F0JsonValue -Value $validReport
    $rankedMutant | Add-Member -NotePropertyName recommendedTreatmentId `
        -NotePropertyValue $validReport.treatmentDefinitions[0].treatmentId
    Assert-F0Test -Condition (Test-F0ReportRejected `
        -Report $rankedMutant -SourceAsset $specifiedSourceAsset -Context $context) `
        -Message 'F0 report gate accepted a treatment recommendation field.'

    $unknownSource = Copy-F0JsonValue -Value $diagnosticObject
    $unknownSource.findings[0].code = 'SHELL.NOT_REGISTERED'
    $unknownPath = Join-Path $tempRoot 'unknown-code.json'
    Write-F0ObjectFixture -Path $unknownPath -Value $unknownSource
    $unknownMatch = Invoke-F0Matcher -SourcePath $unknownPath
    Assert-F0Test -Condition (
        $unknownMatch.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $unknownMatch) -ceq 'MATCH_SOURCE_PROTOCOL_INVALID'
    ) -Message 'F0 did not fail closed on an unknown source code.'

    $duplicateMemberPath = Join-Path $tempRoot 'duplicate-member.json'
    Write-F0TextFixture -Path $duplicateMemberPath `
        -Text '{"schemaVersion":"1.0.0","schemaVersion":"1.0.0"}'
    $duplicateMemberMatch = Invoke-F0Matcher -SourcePath $duplicateMemberPath
    Assert-F0Test -Condition (
        $duplicateMemberMatch.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $duplicateMemberMatch) -ceq 'MATCH_SOURCE_JSON_INVALID'
    ) -Message 'F0 accepted duplicate JSON member names.'

    $bomPath = Join-Path $tempRoot 'bom.json'
    [System.IO.File]::WriteAllBytes(
        $bomPath,
        [byte[]](0xEF, 0xBB, 0xBF) + $utf8NoBom.GetBytes('{}')
    )
    $bomMatch = Invoke-F0Matcher -SourcePath $bomPath
    Assert-F0Test -Condition (
        $bomMatch.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $bomMatch) -ceq 'MATCH_SOURCE_ENCODING_INVALID'
    ) -Message 'F0 accepted a UTF-8 BOM source report.'

    $invalidUtf8Path = Join-Path $tempRoot 'invalid-utf8.json'
    [System.IO.File]::WriteAllBytes($invalidUtf8Path, [byte[]](0x7B, 0xFF, 0x7D))
    $invalidUtf8Match = Invoke-F0Matcher -SourcePath $invalidUtf8Path
    Assert-F0Test -Condition (
        $invalidUtf8Match.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $invalidUtf8Match) -ceq 'MATCH_SOURCE_ENCODING_INVALID'
    ) -Message 'F0 accepted invalid UTF-8 bytes.'

    $oversizedPath = Join-Path $tempRoot 'oversized.json'
    [System.IO.File]::WriteAllBytes($oversizedPath, [byte[]]::new(262145))
    $oversizedMatch = Invoke-F0Matcher -SourcePath $oversizedPath
    Assert-F0Test -Condition (
        $oversizedMatch.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $oversizedMatch) -ceq 'MATCH_SOURCE_FILE_TOO_LARGE'
    ) -Message 'F0 accepted a source report over 256 KiB.'

    foreach ($sensitiveName in @(
        'credentials.json', 'client_secret.json', 'prod-token.json',
        'account.password.json', 'private_key.json', 'service_account.json',
        '.env.production.json'
    )) {
        $sensitivePath = Join-Path $tempRoot $sensitiveName
        Write-F0TextFixture -Path $sensitivePath -Text 'NOT_JSON_AND_MUST_NOT_BE_READ'
        $sensitiveMatch = Invoke-F0Matcher -SourcePath $sensitivePath
        Assert-F0Test -Condition (
            $sensitiveMatch.exitCode -eq 2 -and
            (Get-F0ErrorCode -ProcessResult $sensitiveMatch) -ceq 'MATCH_SOURCE_PATH_UNSAFE'
        ) -Message ('F0 read an obvious sensitive report name: {0}' -f $sensitiveName)
    }
    foreach ($sensitiveDirectoryName in @(
        'secrets', 'prod-secrets', 'my-credentials',
        '.env.production', 'client_secret'
    )) {
        $sensitiveDirectory = Join-Path $tempRoot $sensitiveDirectoryName
        $null = New-Item -ItemType Directory -Path $sensitiveDirectory -Force
        $sensitiveDirectoryPath = Join-Path $sensitiveDirectory 'report.json'
        Write-F0TextFixture -Path $sensitiveDirectoryPath `
            -Text 'NOT_JSON_AND_MUST_NOT_BE_READ'
        $sensitiveDirectoryMatch = Invoke-F0Matcher `
            -SourcePath $sensitiveDirectoryPath
        Assert-F0Test -Condition (
            $sensitiveDirectoryMatch.exitCode -eq 2 -and
            (Get-F0ErrorCode -ProcessResult $sensitiveDirectoryMatch) -ceq
                'MATCH_SOURCE_PATH_UNSAFE'
        ) -Message (
            'F0 read a report inside an obvious sensitive directory: {0}' -f
                $sensitiveDirectoryName
        )
    }

    $relativeMatch = Invoke-F0Process -ScriptPath $matcherPath -Arguments @(
        '-SourceReportPath', 'relative-report.json',
        '-Format', 'Json'
    )
    Assert-F0Test -Condition (
        $relativeMatch.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $relativeMatch) -ceq 'MATCH_SOURCE_PATH_INVALID'
    ) -Message 'F0 accepted a relative source report path.'

    $invalidFormat = Invoke-F0Process -ScriptPath $matcherPath -Arguments @(
        '-SourceReportPath', $specifiedPreflightPath,
        '-Format', 'Yaml'
    )
    Assert-F0Test -Condition (
        $invalidFormat.exitCode -eq 2 -and
        $invalidFormat.stdout.Contains('MATCH_FORMAT_UNSUPPORTED') -and
        [string]::IsNullOrWhiteSpace($invalidFormat.stderr)
    ) -Message 'F0 unsupported format did not fail with a fixed Text error.'

    $unknownParameter = Invoke-F0Process -ScriptPath $matcherPath -Arguments @(
        '-SourceReportPath', $specifiedPreflightPath,
        '-Format', 'Json',
        '-Bogus', 'ignored'
    )
    Assert-F0Test -Condition (
        $unknownParameter.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $unknownParameter) -ceq
            'MATCH_PARAMETER_UNSUPPORTED' -and
        [string]::IsNullOrWhiteSpace($unknownParameter.stderr)
    ) -Message 'F0 silently ignored an unsupported public parameter.'

    $uncMatch = Invoke-F0Process -ScriptPath $matcherPath -Arguments @(
        '-SourceReportPath', '\\server\share\report.json',
        '-Format', 'Json'
    )
    $adsMatch = Invoke-F0Process -ScriptPath $matcherPath -Arguments @(
        '-SourceReportPath', 'C:\safe\report:secret.json',
        '-Format', 'Json'
    )
    Assert-F0Test -Condition (
        $uncMatch.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $uncMatch) -ceq 'MATCH_SOURCE_PATH_UNSAFE' -and
        $adsMatch.exitCode -eq 2 -and
        (Get-F0ErrorCode -ProcessResult $adsMatch) -ceq 'MATCH_SOURCE_PATH_UNSAFE'
    ) -Message 'F0 public path gate does not reject UNC or alternate data streams.'
}
finally {
    $resolvedTempRoot = [System.IO.Path]::GetFullPath($tempRoot)
    $systemTempRoot = [System.IO.Path]::GetFullPath(
        [System.IO.Path]::GetTempPath()
    )
    if (
        $resolvedTempRoot.StartsWith(
            $systemTempRoot,
            [System.StringComparison]::OrdinalIgnoreCase
        ) -and
        [System.IO.Path]::GetFileName($resolvedTempRoot).StartsWith(
            'MakerGuard-F0-contract-',
            [System.StringComparison]::Ordinal
        ) -and
        (Test-Path -LiteralPath $resolvedTempRoot)
    ) {
        Remove-Item -LiteralPath $resolvedTempRoot -Recurse -Force
    }
}

$afterSnapshot = Get-F0FileSnapshot -Paths $snapshotPaths
foreach ($path in $beforeSnapshot.Keys) {
    $before = $beforeSnapshot[$path]
    $after = $afterSnapshot[$path]
    Assert-F0Test -Condition (
        $before.length -eq $after.length -and
        $before.lastWriteTimeUtc -eq $after.lastWriteTimeUtc -and
        $before.sha256 -ceq $after.sha256
    ) -Message ('F0 changed a trusted file: {0}' -f $path)
}

$stopwatch.Stop()
Assert-F0Test -Condition ($stopwatch.Elapsed.TotalSeconds -le 600) `
    -Message 'F0 contract test exceeded the 600 second budget.'

$result = [pscustomobject][ordered]@{
    ok = ($failures.Count -eq 0)
    contractVersion = 'V1.9-B1-F0'
    realSourceKindCount = 4
    contextBindingCount = $context.catalog.contextBindings.Count
    codeExplanationCount = $context.catalog.codeExplanations.Count
    actionExplanationCount = $context.catalog.actionExplanations.Count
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
