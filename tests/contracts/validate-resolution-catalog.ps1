[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$failures = [System.Collections.Generic.List[string]]::new()

function Assert-ResolutionTest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )

    if (-not $Condition) {
        [void]$script:failures.Add($Message)
    }
}

function Copy-ResolutionJsonValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Value)

    return ($Value | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json -Depth 100)
}

function Test-ResolutionCatalogRejected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Value,
        [Parameter(Mandatory)][object]$Registry,
        [Parameter(Mandatory)][string]$SchemaPath
    )

    try {
        $json = $Value | ConvertTo-Json -Depth 100 -Compress
        $schemaValid = Test-Json -Json $json -SchemaFile $SchemaPath -ErrorAction Stop
        if (-not $schemaValid) {
            return $true
        }
        [void](Assert-MakerGuardResolutionCatalogSemantics -Registry $Registry -Catalog $Value)
        return $false
    }
    catch {
        return $true
    }
}

function Test-ResolutionReportRejected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Value,
        [Parameter(Mandatory)][object]$Context
    )

    try {
        [void](Assert-MakerGuardResolutionGuidanceReport -Report $Value -Context $Context)
        return $false
    }
    catch {
        return $true
    }
}

function Invoke-ResolutionTestProcess {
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
            throw 'RESOLUTION_TEST_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            try { $process.Kill($true) } catch { }
            throw 'RESOLUTION_TEST_PROCESS_TIMEOUT'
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

function Get-ResolutionFileSnapshot {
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

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$skillRoot = Join-Path $projectRoot 'skills\ship-ai-project-safely'
$assetRoot = Join-Path $skillRoot 'assets'
$scriptRoot = Join-Path $skillRoot 'scripts'
$registryPath = Join-Path $assetRoot 'diagnostic-registry.v1.json'
$catalogPath = Join-Path $assetRoot 'resolution-catalog.v1.json'
$catalogSchemaPath = Join-Path $assetRoot 'resolution-catalog.schema.json'
$reportSchemaPath = Join-Path $assetRoot 'resolution-guidance-report.schema.json'
$validatorPath = Join-Path $scriptRoot 'validate-resolution-catalog.ps1'
$queryPath = Join-Path $scriptRoot 'get-resolution-guidance.ps1'

$pwsh = Get-Command pwsh.exe -ErrorAction Stop
Assert-ResolutionTest -Condition ($PSVersionTable.PSVersion.Major -eq 7) `
    -Message 'Resolution contracts require PowerShell 7.'
Assert-ResolutionTest -Condition ($pwsh.Version.Major -eq 7) `
    -Message 'Child resolution queries must use PowerShell 7.'
$script:pwshCommand = $pwsh.Source

$snapshotPaths = @(
    $registryPath,
    (Join-Path $assetRoot 'diagnostic-registry.schema.json'),
    $catalogPath,
    $catalogSchemaPath,
    $reportSchemaPath,
    $validatorPath,
    $queryPath,
    $PSCommandPath
)
$beforeSnapshot = Get-ResolutionFileSnapshot -Paths $snapshotPaths

. $validatorPath
$registryRaw = Get-Content -LiteralPath $registryPath -Raw -Encoding utf8
$catalogRaw = Get-Content -LiteralPath $catalogPath -Raw -Encoding utf8
$registry = $registryRaw | ConvertFrom-Json -Depth 100
$catalog = $catalogRaw | ConvertFrom-Json -Depth 100

Assert-ResolutionTest -Condition (
    Test-Json -Json $catalogRaw -SchemaFile $catalogSchemaPath -ErrorAction Stop
) -Message 'Resolution catalog does not satisfy its schema.'
$context = Get-MakerGuardResolutionContext
Assert-ResolutionTest -Condition (
    $context.catalog.catalogVersion -eq 'V1.9-B1-C0b' -and
    $context.catalog.executionAvailability -eq 'NOT_IMPLEMENTED'
) -Message 'Resolution context has the wrong version or execution availability.'
Assert-ResolutionTest -Condition (
    $catalog.codeExplanations.Count -eq 218 -and
    $catalog.actionExplanations.Count -eq 30 -and
    $catalog.contextBindings.Count -eq 269 -and
    $catalog.treatmentDefinitions.Count -le 256
) -Message 'Resolution formal-set counts are not 218/30/269 with at most 256 treatments.'
Assert-ResolutionTest -Condition (
    (Get-Item -LiteralPath $catalogPath).Length -le 1048576 -and
    (Get-Item -LiteralPath $catalogSchemaPath).Length -le 262144 -and
    (Get-Item -LiteralPath $reportSchemaPath).Length -le 262144
) -Message 'A resolution asset exceeds its individual byte budget.'
Assert-ResolutionTest -Condition ($context.assetBytes -le 2097152) `
    -Message 'Trusted resolution assets exceed the 2 MiB aggregate budget.'

$modeCounts = @{}
foreach ($mode in @('USER_DECISION_REQUIRED', 'MANUAL_REQUIRED', 'AUTOMATION_CANDIDATE', 'UNSUPPORTED')) {
    $modeCounts[$mode] = @($catalog.treatmentDefinitions | Where-Object handlingMode -eq $mode).Count
    Assert-ResolutionTest -Condition ($modeCounts[$mode] -gt 0) `
        -Message ('Treatment mode is not represented: {0}' -f $mode)
}
Assert-ResolutionTest -Condition (
    -not ($catalogRaw -match '"(?:executable|args|script|patch|download|install|url|command|argv)"\s*:')
) -Message 'Catalog contains a forbidden executable or tutorial field.'

$queryText = Get-Content -LiteralPath $queryPath -Raw -Encoding utf8
$validatorText = Get-Content -LiteralPath $validatorPath -Raw -Encoding utf8
$queryTokens = $null
$queryParseErrors = $null
$queryAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $queryPath,
    [ref]$queryTokens,
    [ref]$queryParseErrors
)
$validatorTokens = $null
$validatorParseErrors = $null
$validatorAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $validatorPath,
    [ref]$validatorTokens,
    [ref]$validatorParseErrors
)
$queryParameterNames = @(
    $queryAst.ParamBlock.Parameters.Name.VariablePath.UserPath | Sort-Object
)
Assert-ResolutionTest -Condition (
    $queryParseErrors.Count -eq 0 -and
    (($queryParameterNames -join ',') -ceq 'Code,Format,SourceSurface') -and
    $queryText -cnotmatch '\bProjectPath\b'
) -Message 'Resolution query accepts more than SourceSurface, Code and Format.'
$forbiddenProductionCommands = [System.Collections.Generic.HashSet[string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
)
foreach ($commandName in @(
    'Invoke-WebRequest', 'iwr',
    'Invoke-RestMethod', 'irm',
    'Start-Process', 'saps', 'start',
    'Invoke-Expression', 'iex',
    'Set-Content', 'sc',
    'Add-Content', 'ac',
    'Out-File',
    'New-Item', 'ni',
    'Remove-Item', 'ri', 'rm', 'rmdir', 'del', 'erase', 'rd',
    'Move-Item', 'mi', 'move',
    'Copy-Item', 'cpi', 'cp', 'copy'
)) {
    $null = $forbiddenProductionCommands.Add($commandName)
}
$forbiddenProductionInvocations = @()
$forbiddenNetworkTypes = @()
foreach ($productionAst in @($queryAst, $validatorAst)) {
    $forbiddenProductionInvocations += @($productionAst.FindAll({
        param($node)
        if ($node -isnot [System.Management.Automation.Language.CommandAst]) {
            return $false
        }
        $commandName = $node.GetCommandName()
        return (
            -not [string]::IsNullOrWhiteSpace($commandName) -and
            $forbiddenProductionCommands.Contains($commandName)
        )
    }, $true))
    $forbiddenNetworkTypes += @($productionAst.FindAll({
        param($node)
        return (
            $node -is [System.Management.Automation.Language.TypeExpressionAst] -and
            $node.TypeName.FullName -match '^(?:System\.)?Net\.(?:Http\.HttpClient|WebClient)$'
        )
    }, $true))
}
Assert-ResolutionTest -Condition (
    $validatorParseErrors.Count -eq 0 -and
    $forbiddenProductionInvocations.Count -eq 0 -and
    $forbiddenNetworkTypes.Count -eq 0
) -Message 'Resolution production scripts contain network, execution, or filesystem mutation primitives.'

$missingCodeMutant = Copy-ResolutionJsonValue -Value $catalog
$missingCodeMutant.codeExplanations = @($missingCodeMutant.codeExplanations | Select-Object -Skip 1)
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $missingCodeMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a missing code explanation.'

$duplicateCodeMutant = Copy-ResolutionJsonValue -Value $catalog
$duplicateCodeMutant.codeExplanations[1] = Copy-ResolutionJsonValue `
    -Value $duplicateCodeMutant.codeExplanations[0]
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $duplicateCodeMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a duplicate code explanation.'

$orphanActionMutant = Copy-ResolutionJsonValue -Value $catalog
$orphanActionMutant.actionExplanations[0].actionId = 'ORPHAN_ACTION'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $orphanActionMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted an orphan action explanation.'

$contextIdMutant = Copy-ResolutionJsonValue -Value $catalog
$contextIdMutant.contextBindings[0].contextId = 'CTX_0000000000000000000000000000000000000000000000000000000000000000'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $contextIdMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a forged contextId.'

$wrongContextMutant = Copy-ResolutionJsonValue -Value $catalog
$wrongContextMutant.contextBindings[0].emissionContext.code = 'DEPENDENCY.DECLARED_MANAGER_MISMATCH'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $wrongContextMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a context tuple bound to the wrong code.'

$requiredBindingIndex = -1
for ($index = 0; $index -lt $catalog.contextBindings.Count; $index++) {
    if ($catalog.contextBindings[$index].effectiveRequirement -eq 'REQUIRED') {
        $requiredBindingIndex = $index
        break
    }
}
$requirementMutant = Copy-ResolutionJsonValue -Value $catalog
$requirementMutant.contextBindings[$requiredBindingIndex].effectiveRequirement = 'NONE'
$requirementMutant.contextBindings[$requiredBindingIndex].PSObject.Properties.Remove('treatmentIds')
$requirementMutant.contextBindings[$requiredBindingIndex] | Add-Member `
    -NotePropertyName noActionReason `
    -NotePropertyValue '该场景被伪造为无需处理。'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $requirementMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a forged effective requirement.'

$noneBindingIndex = -1
for ($index = 0; $index -lt $catalog.contextBindings.Count; $index++) {
    if ($catalog.contextBindings[$index].effectiveRequirement -eq 'NONE') {
        $noneBindingIndex = $index
        break
    }
}
$noneWithTreatmentMutant = Copy-ResolutionJsonValue -Value $catalog
$noneWithTreatmentMutant.contextBindings[$noneBindingIndex] | Add-Member `
    -NotePropertyName treatmentIds `
    -NotePropertyValue @($catalog.treatmentDefinitions[0].treatmentId)
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $noneWithTreatmentMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a NONE context with a treatment.'

$orphanTreatmentMutant = Copy-ResolutionJsonValue -Value $catalog
$orphanTreatmentMutant.treatmentDefinitions[0].treatmentId = 'TR_ORPHAN_TREATMENT'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $orphanTreatmentMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted an orphan treatment definition.'

$autoIndex = -1
for ($index = 0; $index -lt $catalog.treatmentDefinitions.Count; $index++) {
    if ($catalog.treatmentDefinitions[$index].handlingMode -eq 'AUTOMATION_CANDIDATE') {
        $autoIndex = $index
        break
    }
}
$redAutoMutant = Copy-ResolutionJsonValue -Value $catalog
$redAutoMutant.treatmentDefinitions[$autoIndex].futureRiskLevel = 'RED'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $redAutoMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a RED automation candidate.'

$handlingModeMutant = Copy-ResolutionJsonValue -Value $catalog
$handlingModeMutant.treatmentDefinitions[$autoIndex].handlingMode = 'EXECUTE_AUTOMATICALLY'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $handlingModeMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted an unknown automatic execution type.'

$approvalMutant = Copy-ResolutionJsonValue -Value $catalog
$approvalMutant.treatmentDefinitions[$autoIndex].approvalPolicy = 'NOT_APPLICABLE'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $approvalMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted an automation candidate without versioned approval.'

$reversibilityMutant = Copy-ResolutionJsonValue -Value $catalog
$reversibilityMutant.treatmentDefinitions[$autoIndex].reversibility = 'UNPROVEN'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $reversibilityMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted an automation candidate with unproven reversibility.'

$versionMutant = Copy-ResolutionJsonValue -Value $catalog
$versionMutant.treatmentDefinitions[$autoIndex].versionPolicy.latestAllowed = $true
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $versionMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a latest-version policy.'

$decisionIndex = -1
for ($index = 0; $index -lt $catalog.treatmentDefinitions.Count; $index++) {
    if ($catalog.treatmentDefinitions[$index].handlingMode -eq 'USER_DECISION_REQUIRED') {
        $decisionIndex = $index
        break
    }
}
$decisionMutationMutant = Copy-ResolutionJsonValue -Value $catalog
$decisionMutationMutant.treatmentDefinitions[$decisionIndex].expectedArtifactClasses = @('LOCAL_CONFIGURATION')
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $decisionMutationMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a user-decision treatment that declares a mutation.'

$forbiddenFieldMutant = Copy-ResolutionJsonValue -Value $catalog
$forbiddenFieldMutant.treatmentDefinitions[0] | Add-Member `
    -NotePropertyName executable `
    -NotePropertyValue 'forbidden'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $forbiddenFieldMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog schema accepted an executable field.'

$urlTextMutant = Copy-ResolutionJsonValue -Value $catalog
$urlTextMutant.treatmentDefinitions[0].steps[0].explanation = '打开 https://example.invalid 获取内容。'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $urlTextMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a URL inside natural-language guidance.'

$commandTextMutant = Copy-ResolutionJsonValue -Value $catalog
$commandTextMutant.treatmentDefinitions[0].steps[0].explanation = '运行 npm install 处理依赖。'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $commandTextMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a copyable command inside natural-language guidance.'

$pathTextMutant = Copy-ResolutionJsonValue -Value $catalog
$pathTextMutant.treatmentDefinitions[0].steps[0].explanation = '读取 C:\\private\\project 中的内容。'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $pathTextMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted an absolute path inside natural-language guidance.'

$privilegedTextMutant = Copy-ResolutionJsonValue -Value $catalog
$privilegedTextMutant.treatmentDefinitions[0].steps[0].explanation = '以管理员身份运行后继续。'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected -Value $privilegedTextMutant -Registry $registry -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a privileged operation sequence.'

$unspecifiedExplanationIndex = -1
for ($index = 0; $index -lt $catalog.codeExplanations.Count; $index++) {
    if ($catalog.codeExplanations[$index].code -eq 'LINE_ENDING_POLICY_UNSPECIFIED') {
        $unspecifiedExplanationIndex = $index
        break
    }
}
Assert-ResolutionTest -Condition ($unspecifiedExplanationIndex -ge 0) `
    -Message 'Catalog does not contain the expected unspecified decision explanation.'
$unspecifiedExplanationMutant = Copy-ResolutionJsonValue -Value $catalog
$unspecifiedExplanationMutant.codeExplanations[$unspecifiedExplanationIndex].whyThisHappens = `
    '开工预检已经取得足够的只读证据，确认项目换行策略处于可接受状态。'
Assert-ResolutionTest -Condition (
    Test-ResolutionCatalogRejected `
        -Value $unspecifiedExplanationMutant `
        -Registry $registry `
        -SchemaPath $catalogSchemaPath
) -Message 'Catalog accepted a self-contradictory explanation for an unspecified decision.'

$multiArguments = @(
    '-SourceSurface', 'PREFLIGHT_REASON',
    '-Code', 'LINE_ENDING_POLICY_UNSPECIFIED',
    '-Format', 'Json'
)
$multiProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments $multiArguments
Assert-ResolutionTest -Condition (
    $multiProcess.exitCode -eq 0 -and
    [string]::IsNullOrWhiteSpace($multiProcess.stderr)
) -Message 'Real multi-context JSON query did not exit cleanly.'
$multiReport = $multiProcess.stdout | ConvertFrom-Json -Depth 100
Assert-ResolutionTest -Condition (
    $multiReport.ok -eq $true -and
    $multiReport.selectionStatus -eq 'CONTEXT_REQUIRED' -and
    $multiReport.contexts.Count -ge 2 -and
    @($multiReport.contexts.effectiveRequirement) -contains 'NONE' -and
    @($multiReport.contexts.effectiveRequirement) -contains 'REQUIRED' -and
    $multiReport.executionAvailability -eq 'NOT_IMPLEMENTED'
) -Message 'Mixed NONE/REQUIRED contexts were collapsed or mislabeled.'
Assert-ResolutionTest -Condition (
    Test-Json -Json $multiProcess.stdout -SchemaFile $reportSchemaPath -ErrorAction Stop
) -Message 'Real multi-context JSON query does not satisfy the report schema.'
Assert-ResolutionTest -Condition (
    [System.Text.Encoding]::UTF8.GetByteCount($multiProcess.stdout) -le 262144 -and
    ($context.assetBytes + [System.Text.Encoding]::UTF8.GetByteCount($multiProcess.stdout)) -le 2097152
) -Message 'Real query exceeds the single-report or aggregate byte budget.'

$repeatProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments $multiArguments
Assert-ResolutionTest -Condition (
    $repeatProcess.exitCode -eq 0 -and
    $repeatProcess.stdout -ceq $multiProcess.stdout -and
    $repeatProcess.stderr -ceq $multiProcess.stderr
) -Message 'Repeated identical query is not deterministic.'

$collapsedProducerMutant = Copy-ResolutionJsonValue -Value $multiReport
$collapsedProducerMutant.contexts = @($collapsedProducerMutant.contexts[0])
$collapsedProducerMutant.selectionStatus = 'SINGLE_CONTEXT'
$collapsedProducerMutant.treatments = @()
$collapsedProducerMutant.actions = @()
Assert-ResolutionTest -Condition (
    Test-ResolutionReportRejected -Value $collapsedProducerMutant -Context $context
) -Message 'Report gate accepted a producer that collapsed multi-context guidance.'

$forgedProducerMutant = Copy-ResolutionJsonValue -Value $multiReport
$forgedProducerMutant.treatments += Copy-ResolutionJsonValue -Value $catalog.treatmentDefinitions[0]
Assert-ResolutionTest -Condition (
    Test-ResolutionReportRejected -Value $forgedProducerMutant -Context $context
) -Message 'Report gate accepted an unreferenced treatment from a producer.'

$noneProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'PREFLIGHT_REASON',
    '-Code', 'EDITORCONFIG_CHARSET_READY',
    '-Format', 'Json'
)
$noneReport = $noneProcess.stdout | ConvertFrom-Json -Depth 100
Assert-ResolutionTest -Condition (
    $noneProcess.exitCode -eq 0 -and
    @($noneReport.contexts | Where-Object effectiveRequirement -ne 'NONE').Count -eq 0 -and
    @($noneReport.treatments).Count -eq 0 -and
    @($noneReport.actions).Count -eq 0
) -Message 'Known no-action code did not return a clean exit with no treatment.'

$diagnosticProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'DIAGNOSTIC_CODE',
    '-Code', 'SHELL.INVOKE_EXPRESSION',
    '-Format', 'Text'
)
Assert-ResolutionTest -Condition (
    $diagnosticProcess.exitCode -eq 0 -and
    $diagnosticProcess.stdout.Contains('本次没有读取项目') -and
    $diagnosticProcess.stdout.Contains('目前不会执行') -eq $false -and
    $diagnosticProcess.stdout.Contains('没有执行任何修复') -and
    $diagnosticProcess.stdout.Contains('executionAvailability=NOT_IMPLEMENTED') -and
    [string]::IsNullOrWhiteSpace($diagnosticProcess.stderr)
) -Message 'Real Text query does not clearly state its read-only, non-executing boundary.'

$automationTextProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'PREFLIGHT_REASON',
    '-Code', 'EDITORCONFIG_MISSING',
    '-Format', 'Text'
)
Assert-ResolutionTest -Condition (
    $automationTextProcess.exitCode -eq 0 -and
    $automationTextProcess.stdout.Contains('未来自动化候选，目前不会执行') -and
    $automationTextProcess.stdout.Contains('executionAvailability=NOT_IMPLEMENTED') -and
    [string]::IsNullOrWhiteSpace($automationTextProcess.stderr)
) -Message 'Automation-candidate Text output implies current execution availability.'

$unknownProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'DIAGNOSTIC_CODE',
    '-Code', 'SHELL.NOT_REGISTERED',
    '-Format', 'Json'
)
$unknownReport = $unknownProcess.stdout | ConvertFrom-Json -Depth 20
Assert-ResolutionTest -Condition (
    $unknownProcess.exitCode -eq 2 -and
    $unknownReport.errorCode -eq 'RESOLUTION_CODE_UNKNOWN' -and
    @($unknownReport.notices) -contains 'NO_EXECUTION' -and
    [string]::IsNullOrWhiteSpace($unknownProcess.stderr)
) -Message 'Prefix-valid unknown code did not fail closed with a typed error.'

$wrongSurfaceProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'PREFLIGHT_REASON',
    '-Code', 'SHELL.INVOKE_EXPRESSION',
    '-Format', 'Json'
)
$wrongSurfaceReport = $wrongSurfaceProcess.stdout | ConvertFrom-Json -Depth 20
Assert-ResolutionTest -Condition (
    $wrongSurfaceProcess.exitCode -eq 2 -and
    $wrongSurfaceReport.errorCode -eq 'RESOLUTION_CODE_UNKNOWN'
) -Message 'Code lookup ignored its source surface.'

$invalidCodeProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'DIAGNOSTIC_CODE',
    '-Code', 'shell.invoke_expression',
    '-Format', 'Json'
)
$invalidCodeReport = $invalidCodeProcess.stdout | ConvertFrom-Json -Depth 20
Assert-ResolutionTest -Condition (
    $invalidCodeProcess.exitCode -eq 2 -and
    $invalidCodeReport.errorCode -eq 'RESOLUTION_CODE_INVALID'
) -Message 'Malformed code did not return the typed invalid-code error.'

$invalidSurfaceProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'UNKNOWN_SURFACE',
    '-Code', 'SHELL.INVOKE_EXPRESSION',
    '-Format', 'Json'
)
$invalidSurfaceReport = $invalidSurfaceProcess.stdout | ConvertFrom-Json -Depth 20
Assert-ResolutionTest -Condition (
    $invalidSurfaceProcess.exitCode -eq 2 -and
    $invalidSurfaceReport.errorCode -eq 'RESOLUTION_SOURCE_SURFACE_UNSUPPORTED'
) -Message 'Unknown source surface did not fail closed.'

$invalidFormatProcess = Invoke-ResolutionTestProcess -ScriptPath $queryPath -Arguments @(
    '-SourceSurface', 'DIAGNOSTIC_CODE',
    '-Code', 'SHELL.INVOKE_EXPRESSION',
    '-Format', 'Yaml'
)
Assert-ResolutionTest -Condition (
    $invalidFormatProcess.exitCode -eq 2 -and
    $invalidFormatProcess.stdout.Contains('RESOLUTION_FORMAT_UNSUPPORTED') -and
    [string]::IsNullOrWhiteSpace($invalidFormatProcess.stderr)
) -Message 'Unsupported format did not return the fixed Text error.'

$afterSnapshot = Get-ResolutionFileSnapshot -Paths $snapshotPaths
foreach ($path in $beforeSnapshot.Keys) {
    $before = $beforeSnapshot[$path]
    $after = $afterSnapshot[$path]
    Assert-ResolutionTest -Condition (
        $before.length -eq $after.length -and
        $before.lastWriteTimeUtc -eq $after.lastWriteTimeUtc -and
        $before.sha256 -eq $after.sha256
    ) -Message ('Resolution query changed a trusted file: {0}' -f $path)
}

$result = [pscustomobject][ordered]@{
    ok = ($failures.Count -eq 0)
    contractVersion = 'V1.9-B1-C0b'
    codeExplanationCount = $catalog.codeExplanations.Count
    actionExplanationCount = $catalog.actionExplanations.Count
    treatmentDefinitionCount = $catalog.treatmentDefinitions.Count
    contextBindingCount = $catalog.contextBindings.Count
    modeCounts = $modeCounts
    failureCount = $failures.Count
    failures = @($failures)
}
$result | ConvertTo-Json -Depth 10
if ($failures.Count -gt 0) {
    exit 1
}
exit 0
