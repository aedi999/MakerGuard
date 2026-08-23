[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$failures = [System.Collections.Generic.List[string]]::new()

function Add-ContractFailure {
    param([Parameter(Mandatory)][string]$Message)
    [void]$script:failures.Add($Message)
}

function Assert-Contract {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )

    if (-not $Condition) {
        Add-ContractFailure -Message $Message
    }
}

function Test-SchemaInstance {
    param(
        [Parameter(Mandatory)][object]$Instance,
        [Parameter(Mandatory)][string]$SchemaFile
    )

    try {
        $jsonText = $Instance | ConvertTo-Json -Depth 40 -Compress
        return [bool](Test-Json -Json $jsonText -SchemaFile $SchemaFile -ErrorAction SilentlyContinue)
    }
    catch {
        Add-ContractFailure -Message ('Schema validation threw for {0}: {1}' -f $SchemaFile, $_.Exception.Message)
        return $false
    }
}

function Copy-JsonValue {
    param([Parameter(Mandatory)][object]$Value)

    return ($Value | ConvertTo-Json -Depth 40 -Compress | ConvertFrom-Json -Depth 40)
}

function Test-IsGitMetadataPath {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$CandidatePath
    )

    $gitDirectoryPrefix = (Join-Path $ProjectRoot '.git') + [System.IO.Path]::DirectorySeparatorChar
    return [System.IO.Path]::GetFullPath($CandidatePath).StartsWith(
        $gitDirectoryPrefix,
        [System.StringComparison]::OrdinalIgnoreCase
    )
}

function Get-StateKey {
    param(
        [Parameter(Mandatory)][string]$Phase,
        [Parameter(Mandatory)][string]$Disposition
    )

    return '{0}|{1}' -f $Phase, $Disposition
}

function Get-ReachableStateKeys {
    param(
        [Parameter(Mandatory)][object[]]$Transitions,
        [Parameter(Mandatory)][string]$StartPhase,
        [Parameter(Mandatory)][string]$StartDisposition
    )

    $reachableStates = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    [void]$reachableStates.Add((Get-StateKey -Phase $StartPhase -Disposition $StartDisposition))

    $changed = $true
    while ($changed) {
        $changed = $false
        foreach ($transition in $Transitions) {
            $sourceKey = Get-StateKey -Phase $transition.fromPhase -Disposition $transition.fromDisposition
            $targetKey = Get-StateKey -Phase $transition.toPhase -Disposition $transition.setDisposition
            if ($reachableStates.Contains($sourceKey) -and $reachableStates.Add($targetKey)) {
                $changed = $true
            }
        }
    }

    return @($reachableStates)
}

function Test-StateTransitionEventConsistency {
    param(
        [Parameter(Mandatory)][object]$PreviousState,
        [Parameter(Mandatory)][object]$NextState,
        [Parameter(Mandatory)][object]$Event,
        [Parameter(Mandatory)][object]$StateMachine
    )

    if ($null -eq $PreviousState.currentRun -or $null -eq $NextState.currentRun) {
        return $false
    }

    $previousEvidenceRefs = @($PreviousState.currentRun.evidenceRefs)
    $nextEvidenceRefs = @($NextState.currentRun.evidenceRefs)
    if ($nextEvidenceRefs.Count -ne ($previousEvidenceRefs.Count + 1)) {
        return $false
    }
    for ($evidenceIndex = 0; $evidenceIndex -lt $previousEvidenceRefs.Count; $evidenceIndex++) {
        if ($previousEvidenceRefs[$evidenceIndex] -cne $nextEvidenceRefs[$evidenceIndex]) {
            return $false
        }
    }
    $eventIdAlreadyReferenced = @(
        $previousEvidenceRefs |
            Where-Object { $_ -ceq $Event.eventId }
    ).Count -gt 0
    if ($nextEvidenceRefs[-1] -cne $Event.eventId -or $eventIdAlreadyReferenced) {
        return $false
    }

    if (
        $PreviousState.projectId -ne $Event.projectId -or
        $NextState.projectId -ne $Event.projectId -or
        $NextState.stateVersion -ne ($PreviousState.stateVersion + 1) -or
        $PreviousState.currentRun.runId -ne $Event.runId -or
        $NextState.currentRun.runId -ne $Event.runId -or
        $Event.sequence -ne ($PreviousState.lastEventSequence + 1) -or
        $Event.previousEventHash -ne $PreviousState.lastEventHash -or
        $NextState.lastEventSequence -ne $Event.sequence -or
        $NextState.lastEventHash -ne $Event.eventHash -or
        $NextState.currentRun.phase -ne $Event.phase -or
        $NextState.currentRun.disposition -ne $Event.disposition -or
        $NextState.currentRun.reasonCode -ne $Event.reasonCode
    ) {
        return $false
    }

    $stateChanged = (
        $PreviousState.currentRun.phase -ne $NextState.currentRun.phase -or
        $PreviousState.currentRun.disposition -ne $NextState.currentRun.disposition
    )
    $hasTransitionId = $Event.PSObject.Properties.Name -contains 'transitionId'

    if (-not $stateChanged -and -not $hasTransitionId) {
        return $true
    }
    if (-not $hasTransitionId) {
        return $false
    }

    $matchingTransitions = @(
        $StateMachine.transitions |
            Where-Object id -eq $Event.transitionId
    )
    if ($matchingTransitions.Count -ne 1) {
        return $false
    }

    $transition = $matchingTransitions[0]
    $expectedEventType = ([string]$transition.event).Replace('.', '_').ToUpperInvariant()
    return (
        $transition.fromPhase -eq $PreviousState.currentRun.phase -and
        $transition.fromDisposition -eq $PreviousState.currentRun.disposition -and
        $transition.toPhase -eq $NextState.currentRun.phase -and
        $transition.setDisposition -eq $NextState.currentRun.disposition -and
        $transition.actor -eq $Event.producer -and
        $expectedEventType -eq $Event.eventType -and
        $transition.guardCode -eq $Event.reasonCode -and
        $transition.resumable -eq $NextState.currentRun.resumable -and
        ($transition.resumable -or $null -eq $NextState.currentRun.resumeFrom)
    )
}

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$skillRoot = Join-Path $projectRoot 'skills\ship-ai-project-safely'
$assetRoot = Join-Path $skillRoot 'assets'

$expectedFiles = @(
    '.editorconfig'
    '.gitattributes'
    '.gitignore'
    'AGENTS.md'
    'LICENSE'
    'README.md'
    'SECURITY.md'
    'skills/ship-ai-project-safely/SKILL.md'
    'skills/ship-ai-project-safely/agents/openai.yaml'
    'skills/ship-ai-project-safely/references/core-contract.md'
    'skills/ship-ai-project-safely/references/error-taxonomy.md'
    'skills/ship-ai-project-safely/references/safety-boundaries.md'
    'skills/ship-ai-project-safely/assets/state-machine.schema.json'
    'skills/ship-ai-project-safely/assets/state-machine.v1.json'
    'skills/ship-ai-project-safely/assets/failure-rule.schema.json'
    'skills/ship-ai-project-safely/assets/evidence-event.schema.json'
    'skills/ship-ai-project-safely/assets/project-state.schema.json'
    'skills/ship-ai-project-safely/assets/diagnostic-invocation-error.schema.json'
    'skills/ship-ai-project-safely/assets/diagnostic-registry.schema.json'
    'skills/ship-ai-project-safely/assets/diagnostic-registry.v1.json'
    'skills/ship-ai-project-safely/assets/diagnostic-report.schema.json'
    'skills/ship-ai-project-safely/assets/preflight-report.schema.json'
    'skills/ship-ai-project-safely/assets/resolution-catalog.schema.json'
    'skills/ship-ai-project-safely/assets/resolution-catalog.v1.json'
    'skills/ship-ai-project-safely/assets/resolution-guidance-report.schema.json'
    'skills/ship-ai-project-safely/assets/resolution-context-match-report.schema.json'
    'skills/ship-ai-project-safely/scripts/probe-host.ps1'
    'skills/ship-ai-project-safely/scripts/check-dependencies.ps1'
    'skills/ship-ai-project-safely/scripts/check-encoding.ps1'
    'skills/ship-ai-project-safely/scripts/check-powershell-semantics.ps1'
    'skills/ship-ai-project-safely/scripts/check-project-readiness.ps1'
    'skills/ship-ai-project-safely/scripts/invoke-diagnostics.ps1'
    'skills/ship-ai-project-safely/scripts/invoke-preflight.ps1'
    'skills/ship-ai-project-safely/scripts/validate-diagnostic-protocol.ps1'
    'skills/ship-ai-project-safely/scripts/get-resolution-guidance.ps1'
    'skills/ship-ai-project-safely/scripts/validate-resolution-catalog.ps1'
    'skills/ship-ai-project-safely/scripts/validate-resolution-context-match.ps1'
    'skills/ship-ai-project-safely/scripts/match-resolution-contexts.ps1'
    'tests/contracts/validate-contracts.ps1'
    'tests/contracts/validate-diagnostic-protocol.ps1'
    'tests/contracts/validate-resolution-catalog.ps1'
    'tests/contracts/validate-resolution-context-match.ps1'
    'tests/contracts/validate-codex-windows-handoff.ps1'
    'tests/diagnostics/validate-readonly-diagnostics.ps1'
    'tests/diagnostics/validate-encoding-diagnostics.ps1'
    'tests/diagnostics/validate-powershell-semantics.ps1'
    'tests/diagnostics/validate-preflight-readiness.ps1'
) | Sort-Object

$actualFileObjects = @(
    Get-ChildItem -LiteralPath $projectRoot -Recurse -File -Force |
        Where-Object { -not (Test-IsGitMetadataPath -ProjectRoot $projectRoot -CandidatePath $_.FullName) }
)
$actualFiles = @(
    $actualFileObjects |
        ForEach-Object {
            [System.IO.Path]::GetRelativePath($projectRoot, $_.FullName).Replace('\', '/')
        } |
        Sort-Object
)

Assert-Contract -Condition ($actualFiles.Count -eq $expectedFiles.Count) -Message (
    'Expected {0} project files but found {1}' -f $expectedFiles.Count, $actualFiles.Count
)

$fileDifference = Compare-Object -ReferenceObject $expectedFiles -DifferenceObject $actualFiles
Assert-Contract -Condition ($null -eq $fileDifference) -Message (
    'Project file allowlist mismatch: {0}' -f (($fileDifference | Out-String).Trim())
)
$allowlistMatches = $actualFiles.Count -eq $expectedFiles.Count -and $null -eq $fileDifference

$syntheticGitPaths = [ordered]@{
    '.git/config' = $true
    '.github/workflows/contracts.yml' = $false
    '.gitignore' = $false
    '.gitattributes' = $false
    '.git-anything' = $false
}
foreach ($relativePath in $syntheticGitPaths.Keys) {
    $candidatePath = Join-Path $projectRoot $relativePath
    $isExcluded = Test-IsGitMetadataPath -ProjectRoot $projectRoot -CandidatePath $candidatePath
    Assert-Contract -Condition ($isExcluded -eq $syntheticGitPaths[$relativePath]) -Message (
        'Git metadata path classification is wrong for {0}' -f $relativePath
    )
}
$githubPathWronglyExcluded = Test-IsGitMetadataPath -ProjectRoot $projectRoot -CandidatePath (
    Join-Path $projectRoot '.github/workflows/contracts.yml'
)

if (-not $allowlistMatches) {
    [pscustomobject]@{
        ok = $false
        contractVersion = 'V1.10-B1-CW0'
        stage = 'ALLOWLIST'
        failureCount = $failures.Count
        failures = @($failures)
        unknownFileContentRead = $false
    } | ConvertTo-Json -Depth 8
    exit 1
}

$publicFileLimits = [ordered]@{
    '.editorconfig' = 65536
    '.gitattributes' = 65536
    '.gitignore' = 65536
    'LICENSE' = 65536
    'README.md' = 131072
    'SECURITY.md' = 131072
}
foreach ($relativePath in $publicFileLimits.Keys) {
    $publicFile = Get-Item -LiteralPath (Join-Path $projectRoot $relativePath) -Force
    Assert-Contract -Condition (
        -not $publicFile.PSIsContainer -and
        ($publicFile.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0 -and
        $publicFile.Length -le $publicFileLimits[$relativePath]
    ) -Message ('Public project file is unsafe or oversized: {0}' -f $relativePath)
}

$editorConfigText = Get-Content -LiteralPath (Join-Path $projectRoot '.editorconfig') -Raw -Encoding utf8
foreach ($requiredEditorConfigRule in @(
    '(?im)^root\s*=\s*true\s*$',
    '(?im)^\[\*\]\s*$',
    '(?im)^charset\s*=\s*utf-8\s*$',
    '(?im)^end_of_line\s*=\s*lf\s*$',
    '(?im)^insert_final_newline\s*=\s*true\s*$'
)) {
    Assert-Contract -Condition ($editorConfigText -match $requiredEditorConfigRule) -Message (
        'Required .editorconfig rule is missing: {0}' -f $requiredEditorConfigRule
    )
}

$gitAttributesText = (
    Get-Content -LiteralPath (Join-Path $projectRoot '.gitattributes') -Raw -Encoding utf8
).Trim()
Assert-Contract -Condition ($gitAttributesText -ceq '* text=auto eol=lf') -Message (
    '.gitattributes must contain the canonical R0 LF rule'
)

$gitIgnoreText = Get-Content -LiteralPath (Join-Path $projectRoot '.gitignore') -Raw -Encoding utf8
foreach ($requiredIgnoreRule in @('.env', '.env.*', '*.pem', '*.key', 'node_modules/', '*.log')) {
    Assert-Contract -Condition (
        @($gitIgnoreText -split '\r?\n') -ccontains $requiredIgnoreRule
    ) -Message ('Required .gitignore rule is missing: {0}' -f $requiredIgnoreRule)
}

$licenseText = Get-Content -LiteralPath (Join-Path $projectRoot 'LICENSE') -Raw -Encoding utf8
Assert-Contract -Condition (
    $licenseText.StartsWith('MIT License', [System.StringComparison]::Ordinal) -and
    $licenseText.Contains('Copyright (c) 2026 aedi999', [System.StringComparison]::Ordinal) -and
    $licenseText.Contains('Permission is hereby granted, free of charge', [System.StringComparison]::Ordinal) -and
    $licenseText.Contains('THE SOFTWARE IS PROVIDED "AS IS"', [System.StringComparison]::Ordinal)
) -Message 'LICENSE is not the expected MIT grant and disclaimer'

$readmeText = Get-Content -LiteralPath (Join-Path $projectRoot 'README.md') -Raw -Encoding utf8
Assert-Contract -Condition (
    $readmeText.Contains('scripts\invoke-preflight.ps1', [System.StringComparison]::Ordinal) -and
    $readmeText.Contains('scripts\invoke-diagnostics.ps1', [System.StringComparison]::Ordinal) -and
    $readmeText.Contains('scripts\get-resolution-guidance.ps1', [System.StringComparison]::Ordinal) -and
    $readmeText.Contains('scripts\match-resolution-contexts.ps1', [System.StringComparison]::Ordinal) -and
    $readmeText.Contains('PowerShell 7', [System.StringComparison]::Ordinal) -and
    $readmeText.Contains('[MIT License](LICENSE)', [System.StringComparison]::Ordinal) -and
    -not $readmeText.Contains('TODO', [System.StringComparison]::OrdinalIgnoreCase)
) -Message 'README does not document the actual entry points, requirements, and license'

$securityText = Get-Content -LiteralPath (Join-Path $projectRoot 'SECURITY.md') -Raw -Encoding utf8
Assert-Contract -Condition (
    $securityText.Contains('Private Vulnerability Reporting', [System.StringComparison]::Ordinal) -and
    $securityText.Contains('不要在公开 Issue', [System.StringComparison]::Ordinal) -and
    $securityText.Contains('不要在公开 Issue、评论或截图中披露', [System.StringComparison]::Ordinal)
) -Message 'SECURITY.md does not define a private, non-sensitive reporting route'

$initialFileHashes = @{}
foreach ($relativePath in $expectedFiles) {
    $absolutePath = Join-Path $projectRoot $relativePath
    $initialFileHashes[$relativePath] = (Get-FileHash -LiteralPath $absolutePath -Algorithm SHA256).Hash
}

$schemaFiles = @(
    'state-machine.schema.json'
    'failure-rule.schema.json'
    'evidence-event.schema.json'
    'project-state.schema.json'
    'diagnostic-report.schema.json'
    'preflight-report.schema.json'
    'diagnostic-registry.schema.json'
    'diagnostic-invocation-error.schema.json'
    'resolution-catalog.schema.json'
    'resolution-guidance-report.schema.json'
    'resolution-context-match-report.schema.json'
)

foreach ($schemaName in $schemaFiles) {
    $schemaPath = Join-Path $assetRoot $schemaName
    try {
        $schema = Get-Content -LiteralPath $schemaPath -Raw -Encoding utf8 | ConvertFrom-Json -Depth 100
        $expectedSchemaVersion = if ($schemaName -eq 'diagnostic-report.schema.json') {
            '1.2.1'
        }
        elseif ($schemaName -eq 'preflight-report.schema.json') {
            '1.0.0'
        }
        elseif ($schemaName -in @(
            'diagnostic-registry.schema.json',
            'diagnostic-invocation-error.schema.json',
            'resolution-catalog.schema.json',
            'resolution-guidance-report.schema.json',
            'resolution-context-match-report.schema.json'
        )) {
            '1.0.0'
        }
        else {
            '1.1.0'
        }
        $actualSchemaVersion = if ($schemaName -eq 'preflight-report.schema.json') {
            $schema.'$defs'.report.properties.schemaVersion.const
        }
        elseif ($schemaName -in @(
            'resolution-guidance-report.schema.json',
            'resolution-context-match-report.schema.json'
        )) {
            $schema.'$defs'.successReport.properties.schemaVersion.const
        }
        else {
            $schema.properties.schemaVersion.const
        }
        Assert-Contract -Condition ($actualSchemaVersion -eq $expectedSchemaVersion) -Message (
            'Schema version is not {0}: {1}' -f $expectedSchemaVersion, $schemaName
        )
    }
    catch {
        Add-ContractFailure -Message ('Schema is not valid JSON: {0}: {1}' -f $schemaName, $_.Exception.Message)
    }
}

$diagnosticRegistryPath = Join-Path $assetRoot 'diagnostic-registry.v1.json'
$diagnosticRegistrySchemaPath = Join-Path $assetRoot 'diagnostic-registry.schema.json'
$diagnosticRegistryFile = Get-Item -LiteralPath $diagnosticRegistryPath -Force
$diagnosticRegistry = Get-Content -LiteralPath $diagnosticRegistryPath -Raw -Encoding utf8 |
    ConvertFrom-Json -Depth 100
Assert-Contract -Condition ($diagnosticRegistryFile.Length -le 524288) -Message (
    'Diagnostic registry exceeds the 512 KiB budget'
)
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $diagnosticRegistry -SchemaFile $diagnosticRegistrySchemaPath
) -Message 'Diagnostic registry does not pass its schema'
Assert-Contract -Condition (
    $diagnosticRegistry.executionAvailability -eq 'NOT_IMPLEMENTED'
) -Message 'C0a registry must not claim repair execution'
Assert-Contract -Condition (
    $diagnosticRegistry.codeEntries.Count -eq 218 -and
    $diagnosticRegistry.actionEntries.Count -eq 30 -and
    $diagnosticRegistry.emissionContexts.Count -eq 269
) -Message 'Diagnostic registry formal-set counts are not 218/30/269'
foreach ($expectedSourceCount in ([ordered]@{
    PREFLIGHT_REASON = 92
    DIAGNOSTIC_CODE = 108
    PREFLIGHT_INVOCATION_ERROR = 11
    DIAGNOSTIC_INVOCATION_ERROR = 7
}).GetEnumerator()) {
    $actualSourceCount = @(
        $diagnosticRegistry.codeEntries |
            Where-Object sourceSurface -eq $expectedSourceCount.Key
    ).Count
    Assert-Contract -Condition ($actualSourceCount -eq $expectedSourceCount.Value) -Message (
        'Diagnostic registry source count mismatch for {0}' -f $expectedSourceCount.Key
    )
}

$resolutionCatalogPath = Join-Path $assetRoot 'resolution-catalog.v1.json'
$resolutionCatalogSchemaPath = Join-Path $assetRoot 'resolution-catalog.schema.json'
$resolutionReportSchemaPath = Join-Path $assetRoot 'resolution-guidance-report.schema.json'
$resolutionCatalogFile = Get-Item -LiteralPath $resolutionCatalogPath -Force
$resolutionCatalogRaw = Get-Content -LiteralPath $resolutionCatalogPath -Raw -Encoding utf8
$resolutionCatalog = $resolutionCatalogRaw | ConvertFrom-Json -Depth 100
Assert-Contract -Condition ($resolutionCatalogFile.Length -le 1048576) -Message (
    'Resolution catalog exceeds the 1 MiB budget'
)
Assert-Contract -Condition (
    Test-Json -Json $resolutionCatalogRaw `
        -SchemaFile $resolutionCatalogSchemaPath `
        -ErrorAction SilentlyContinue
) -Message 'Resolution catalog does not pass its schema'
Assert-Contract -Condition (
    $resolutionCatalog.executionAvailability -eq 'NOT_IMPLEMENTED'
) -Message 'C0b catalog must not claim repair execution'
Assert-Contract -Condition (
    $resolutionCatalog.codeExplanations.Count -eq 218 -and
    $resolutionCatalog.actionExplanations.Count -eq 30 -and
    $resolutionCatalog.contextBindings.Count -eq 269 -and
    $resolutionCatalog.treatmentDefinitions.Count -le 256
) -Message 'Resolution catalog formal-set counts are not 218/30/269 with at most 256 treatments'
try {
    . (Join-Path $skillRoot 'scripts\validate-resolution-catalog.ps1')
    $resolutionContext = Get-MakerGuardResolutionContext
    Assert-Contract -Condition ($resolutionContext.assetBytes -le 2097152) -Message (
        'Resolution registry, catalog and schemas exceed the 2 MiB trusted-asset budget'
    )
}
catch {
    Add-ContractFailure -Message 'Resolution catalog semantic validation failed'
}

$resolutionMatchSchemaPath = Join-Path $assetRoot 'resolution-context-match-report.schema.json'
try {
    . (Join-Path $skillRoot 'scripts\validate-resolution-context-match.ps1')
    $resolutionMatchSchemaAsset = Get-MakerGuardMatchJsonAsset `
        -Path $resolutionMatchSchemaPath -MaxBytes 262144
    $resolutionMatchContext = Get-MakerGuardResolutionMatchContext `
        -ReportSchemaAsset $resolutionMatchSchemaAsset
    Assert-Contract -Condition (
        $resolutionMatchContext.registry.emissionContexts.Count -eq 269 -and
        $resolutionMatchContext.catalog.contextBindings.Count -eq 269 -and
        $resolutionMatchContext.assetBytes -le 2097152
    ) -Message 'F0 matcher did not load the exact bounded C0a/C0b formal set'
}
catch {
    Add-ContractFailure -Message 'F0 matcher trusted-asset validation failed'
}

$machinePath = Join-Path $assetRoot 'state-machine.v1.json'
$machineSchemaPath = Join-Path $assetRoot 'state-machine.schema.json'
$machine = Get-Content -LiteralPath $machinePath -Raw -Encoding utf8 | ConvertFrom-Json -Depth 100

Assert-Contract -Condition (Test-SchemaInstance -Instance $machine -SchemaFile $machineSchemaPath) -Message 'State machine does not satisfy its schema'

$missingDispositionMachine = Copy-JsonValue -Value $machine
[void]$missingDispositionMachine.transitions[0].PSObject.Properties.Remove('fromDisposition')
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $missingDispositionMachine -SchemaFile $machineSchemaPath)
) -Message 'State-machine schema accepted a transition without fromDisposition'

$missingActorMachine = Copy-JsonValue -Value $machine
[void]$missingActorMachine.transitions[0].PSObject.Properties.Remove('actor')
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $missingActorMachine -SchemaFile $machineSchemaPath)
) -Message 'State-machine schema accepted a transition without actor'

$closedHoldMachine = Copy-JsonValue -Value $machine
$closedHoldTransition = [pscustomobject][ordered]@{
    id = 't31'
    fromPhase = 'DISCOVER'
    fromDisposition = 'CONTINUE'
    actor = 'PROBE'
    event = 'discovery.closed_hold'
    guardCode = 'DISCOVERY_CLOSED_HOLD'
    toPhase = 'CLOSED'
    setDisposition = 'HOLD'
    requiresEvidence = $true
    resumable = $true
}
$closedHoldMachine.transitions = @($closedHoldMachine.transitions) + $closedHoldTransition
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $closedHoldMachine -SchemaFile $machineSchemaPath)
) -Message 'State-machine schema accepted CLOSED/HOLD/resumable true'

$duplicateTransitionIds = @(
    $machine.transitions.id |
        Group-Object |
        Where-Object Count -gt 1
)
Assert-Contract -Condition ($duplicateTransitionIds.Count -eq 0) -Message 'State machine contains duplicate transition IDs'

$duplicateSourceEvents = @(
    $machine.transitions |
        ForEach-Object {
            Get-StateKey -Phase $_.fromPhase -Disposition ('{0}|{1}' -f $_.fromDisposition, $_.event)
        } |
        Group-Object |
        Where-Object Count -gt 1
)
Assert-Contract -Condition ($duplicateSourceEvents.Count -eq 0) -Message (
    'State machine contains non-deterministic duplicate source events: {0}' -f (
        @($duplicateSourceEvents | ForEach-Object Name) -join ', '
    )
)

$implicitTransitionSources = @(
    $machine.transitions |
        Where-Object {
            -not ($_.PSObject.Properties.Name -contains 'fromDisposition') -or
            -not ($_.PSObject.Properties.Name -contains 'actor')
        }
)
Assert-Contract -Condition ($implicitTransitionSources.Count -eq 0) -Message (
    'Every transition must declare fromDisposition and actor'
)

$executeEntries = @($machine.transitions | Where-Object toPhase -eq 'EXECUTE')
Assert-Contract -Condition ($executeEntries.Count -eq 1) -Message 'Exactly one transition may enter EXECUTE'
Assert-Contract -Condition (
    $executeEntries.Count -eq 1 -and
    $executeEntries[0].id -eq 't13' -and
    $executeEntries[0].fromPhase -eq 'APPROVAL' -and
    $executeEntries[0].fromDisposition -eq 'CONTINUE' -and
    $executeEntries[0].actor -eq 'APPROVAL_GATE'
) -Message 'EXECUTE entry is not bound to APPROVAL/CONTINUE/APPROVAL_GATE'

$approvalHoldCanMatchExecute = @(
    $machine.transitions |
        Where-Object {
            $_.fromPhase -eq 'APPROVAL' -and
            $_.fromDisposition -eq 'HOLD' -and
            $_.toPhase -eq 'EXECUTE'
        }
).Count -gt 0
Assert-Contract -Condition (-not $approvalHoldCanMatchExecute) -Message 'APPROVAL/HOLD can match an EXECUTE transition'

$outcomeAssignments = @(
    $machine.transitions |
        Where-Object setDisposition -in @('GO', 'NO_GO')
)
Assert-Contract -Condition (
    @($outcomeAssignments | Where-Object actor -ne 'VERIFIER').Count -eq 0
) -Message 'A non-verifier actor can assign GO or NO_GO'

$closedOutgoing = @($machine.transitions | Where-Object fromPhase -eq 'CLOSED')
Assert-Contract -Condition ($closedOutgoing.Count -eq 0) -Message 'CLOSED has outgoing transitions'

$closedEntries = @($machine.transitions | Where-Object toPhase -eq 'CLOSED')
Assert-Contract -Condition (
    @(
        $closedEntries |
            Where-Object {
                $_.setDisposition -notin @('GO', 'NO_GO', 'CANCELLED') -or $_.resumable
            }
    ).Count -eq 0
) -Message 'CLOSED accepts a non-terminal or resumable transition'

$verificationPassed = @($machine.transitions | Where-Object id -eq 't22')
$verifyGoAssignments = @(
    $machine.transitions |
        Where-Object { $_.fromPhase -eq 'VERIFY' -and $_.setDisposition -eq 'GO' }
)
Assert-Contract -Condition (
    $verificationPassed.Count -eq 1 -and
    $verifyGoAssignments.Count -eq 1 -and
    $verifyGoAssignments[0].id -eq 't22' -and
    $verificationPassed[0].fromPhase -eq 'VERIFY' -and
    $verificationPassed[0].fromDisposition -eq 'CONTINUE' -and
    $verificationPassed[0].actor -eq 'VERIFIER' -and
    $verificationPassed[0].event -eq 'verification.passed' -and
    $verificationPassed[0].guardCode -eq 'VERIFICATION_CHECKS_PASS' -and
    $verificationPassed[0].toPhase -eq 'DELIVER' -and
    $verificationPassed[0].setDisposition -eq 'GO'
) -Message 'VERIFY success must enter DELIVER/GO'

$verificationFailed = @($machine.transitions | Where-Object id -eq 't25')
$verifyNoGoAssignments = @(
    $machine.transitions |
        Where-Object { $_.fromPhase -eq 'VERIFY' -and $_.setDisposition -eq 'NO_GO' }
)
Assert-Contract -Condition (
    $verificationFailed.Count -eq 1 -and
    $verifyNoGoAssignments.Count -eq 1 -and
    $verifyNoGoAssignments[0].id -eq 't25' -and
    $verificationFailed[0].fromPhase -eq 'VERIFY' -and
    $verificationFailed[0].fromDisposition -eq 'CONTINUE' -and
    $verificationFailed[0].actor -eq 'VERIFIER' -and
    $verificationFailed[0].event -eq 'verification.failed' -and
    $verificationFailed[0].guardCode -eq 'VERIFICATION_CRITICAL_CHECK_FAILED' -and
    $verificationFailed[0].toPhase -eq 'DELIVER' -and
    $verificationFailed[0].setDisposition -eq 'NO_GO'
) -Message 'VERIFY failure must enter DELIVER/NO_GO'

$deliverGoTransitions = @(
    $machine.transitions |
        Where-Object { $_.fromPhase -eq 'DELIVER' -and $_.fromDisposition -eq 'GO' }
)
Assert-Contract -Condition (
    $deliverGoTransitions.Count -eq 1 -and
    $deliverGoTransitions[0].toPhase -eq 'CLOSED' -and
    $deliverGoTransitions[0].setDisposition -eq 'GO'
) -Message 'DELIVER/GO must only preserve GO into CLOSED'

$deliverNoGoTransitions = @(
    $machine.transitions |
        Where-Object { $_.fromPhase -eq 'DELIVER' -and $_.fromDisposition -eq 'NO_GO' }
)
Assert-Contract -Condition (
    $deliverNoGoTransitions.Count -eq 1 -and
    $deliverNoGoTransitions[0].toPhase -eq 'CLOSED' -and
    $deliverNoGoTransitions[0].setDisposition -eq 'NO_GO'
) -Message 'DELIVER/NO_GO must only preserve NO_GO into CLOSED'

$diagnosticGoTransitions = @(
    $machine.transitions |
        Where-Object {
            $_.fromPhase -eq 'DELIVER' -and
            $_.fromDisposition -eq 'CONTINUE' -and
            $_.setDisposition -eq 'GO'
        }
)
Assert-Contract -Condition (
    $diagnosticGoTransitions.Count -eq 1 -and
    $diagnosticGoTransitions[0].actor -eq 'VERIFIER' -and
    $diagnosticGoTransitions[0].guardCode -eq 'VERIFIER_RECEIPT_COMPLETE'
) -Message 'Diagnostic delivery can reach GO without a verifier receipt'

Assert-Contract -Condition ($machine.budgets.maxAttempts -eq 3) -Message 'maxAttempts must equal 3'
Assert-Contract -Condition ($machine.budgets.unchangedErrorRetries -eq 0) -Message 'unchangedErrorRetries must equal 0'
Assert-Contract -Condition ($machine.budgets.maxConcurrentActions -eq 1) -Message 'maxConcurrentActions must equal 1'
Assert-Contract -Condition ($machine.budgets.paidExternalCalls -eq 0) -Message 'paidExternalCalls must equal 0'

$initialReachabilityParameters = @{
    Transitions = @($machine.transitions)
    StartPhase = $machine.initialPhase
    StartDisposition = $machine.initialDisposition
}
$reachableStateKeys = Get-ReachableStateKeys @initialReachabilityParameters
$unreachableTransitionSources = @(
    $machine.transitions |
        Where-Object {
            $sourceKey = Get-StateKey -Phase $_.fromPhase -Disposition $_.fromDisposition
            $sourceKey -notin $reachableStateKeys
        }
)
Assert-Contract -Condition ($unreachableTransitionSources.Count -eq 0) -Message (
    'Unreachable transition source states: {0}' -f (
        @($unreachableTransitionSources | ForEach-Object { $_.id }) -join ', '
    )
)

$reachablePhases = @(
    $reachableStateKeys |
        ForEach-Object { ($_ -split '\|', 2)[0] } |
        Sort-Object -Unique
)
$unreachablePhases = @($machine.phases | Where-Object { $_ -notin $reachablePhases })
Assert-Contract -Condition ($unreachablePhases.Count -eq 0) -Message (
    'Unreachable phases: {0}' -f ($unreachablePhases -join ', ')
)

$transitionSourceKeys = @(
    $machine.transitions |
        ForEach-Object { Get-StateKey -Phase $_.fromPhase -Disposition $_.fromDisposition } |
        Sort-Object -Unique
)
$nonterminalDeadEnds = @(
    $reachableStateKeys |
        Where-Object { -not $_.StartsWith('CLOSED|') -and $_ -notin $transitionSourceKeys } |
        Sort-Object
)
Assert-Contract -Condition ($nonterminalDeadEnds.Count -eq 0) -Message (
    'Reachable non-CLOSED dead-end states: {0}' -f ($nonterminalDeadEnds -join ', ')
)

$verificationFailureCanReachGo = $true
if ($verificationFailed.Count -eq 1) {
    $failureReachabilityParameters = @{
        Transitions = @($machine.transitions)
        StartPhase = $verificationFailed[0].toPhase
        StartDisposition = $verificationFailed[0].setDisposition
    }
    $verificationFailureReachableStates = Get-ReachableStateKeys @failureReachabilityParameters
    $verificationFailureCanReachGo = @(
        $verificationFailureReachableStates |
            Where-Object { ($_ -split '\|', 2)[1] -eq 'GO' }
    ).Count -gt 0
}
Assert-Contract -Condition (-not $verificationFailureCanReachGo) -Message 'Verification failure can later reach GO'

$failureRule = [ordered]@{
    schemaVersion = '1.1.0'
    id = 'HOST.PS_VERSION_MIXED'
    version = '1.0.0'
    priority = 100
    title = 'PowerShell major versions are mixed'
    signals = @(
        [ordered]@{
            source = 'HOST'
            field = 'powershell.major'
            operator = 'NE'
            value = 7
        }
    )
    preconditions = @()
    classification = 'HOST_ENV'
    confidence = 'DETERMINISTIC'
    defaultDisposition = 'HOLD'
    userExplanation = '当前命令不是由已确认的 PowerShell 7 执行，先停止并统一宿主。'
    safeActions = @('Resolve the PowerShell executable and version.')
    forbiddenActions = @('Do not modify product code.')
    verification = @('Re-run the host version probe.')
    rollback = @()
    escalation = @('Stop when PowerShell 7 is unavailable.')
    fingerprintFields = @('id', 'powershell.major')
}

$failureRuleSchemaPath = Join-Path $assetRoot 'failure-rule.schema.json'
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $failureRule -SchemaFile $failureRuleSchemaPath
) -Message 'Valid failure rule was rejected'

$existsRule = Copy-JsonValue -Value $failureRule
$existsRule.signals[0].operator = 'EXISTS'
[void]$existsRule.signals[0].PSObject.Properties.Remove('value')
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $existsRule -SchemaFile $failureRuleSchemaPath
) -Message 'Valid EXISTS rule without value was rejected'

$lowHoldRule = Copy-JsonValue -Value $failureRule
$lowHoldRule.confidence = 'LOW'
$lowHoldRule.defaultDisposition = 'HOLD'
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $lowHoldRule -SchemaFile $failureRuleSchemaPath
) -Message 'Valid LOW/HOLD rule was rejected'

$lowNeedsFixRule = Copy-JsonValue -Value $failureRule
$lowNeedsFixRule.confidence = 'LOW'
$lowNeedsFixRule.defaultDisposition = 'NEEDS_FIX'
$lowNeedsFixRuleAccepted = Test-SchemaInstance -Instance $lowNeedsFixRule -SchemaFile $failureRuleSchemaPath
Assert-Contract -Condition (-not $lowNeedsFixRuleAccepted) -Message 'LOW confidence rule can assign NEEDS_FIX'

$ruleDeclaredNoGo = Copy-JsonValue -Value $failureRule
$ruleDeclaredNoGo.defaultDisposition = 'NO_GO'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $ruleDeclaredNoGo -SchemaFile $failureRuleSchemaPath)
) -Message 'Failure rule can declare verifier-only NO_GO'

$eqNoValueRule = Copy-JsonValue -Value $failureRule
$eqNoValueRule.signals[0].operator = 'EQ'
[void]$eqNoValueRule.signals[0].PSObject.Properties.Remove('value')
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $eqNoValueRule -SchemaFile $failureRuleSchemaPath)
) -Message 'EQ without value was accepted'

$existsWithValueRule = Copy-JsonValue -Value $failureRule
$existsWithValueRule.signals[0].operator = 'EXISTS'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $existsWithValueRule -SchemaFile $failureRuleSchemaPath)
) -Message 'EXISTS with value was accepted'

$matchesNumberRule = Copy-JsonValue -Value $failureRule
$matchesNumberRule.signals[0].operator = 'MATCHES'
$matchesNumberRule.signals[0].value = 7
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $matchesNumberRule -SchemaFile $failureRuleSchemaPath)
) -Message 'MATCHES with a non-string value was accepted'

$inScalarRule = Copy-JsonValue -Value $failureRule
$inScalarRule.signals[0].operator = 'IN'
$inScalarRule.signals[0].value = 'seven'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $inScalarRule -SchemaFile $failureRuleSchemaPath)
) -Message 'IN with a non-array value was accepted'

$numericStringRule = Copy-JsonValue -Value $failureRule
$numericStringRule.signals[0].operator = 'GTE'
$numericStringRule.signals[0].value = '7'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $numericStringRule -SchemaFile $failureRuleSchemaPath)
) -Message 'Numeric comparison with a non-number value was accepted'

$hashA = ('a' * 64) -join ''
$hashB = ('b' * 64) -join ''
$validEvidenceEvent = [ordered]@{
    schemaVersion = '1.1.0'
    eventId = '11111111-1111-4111-8111-111111111111'
    projectId = $hashA
    runId = '22222222-2222-4222-8222-222222222222'
    sequence = 0
    occurredAt = '2026-08-11T05:00:00Z'
    phase = 'DISCOVER'
    disposition = 'CONTINUE'
    eventType = 'TOOL_RESOLVED'
    producer = 'PROBE'
    reasonCode = 'TOOL_IDENTITY_CONFIRMED'
    evidence = @(
        [ordered]@{
            kind = 'TOOL_IDENTITY'
            code = 'POWERSHELL_RESOLVED'
            toolName = 'pwsh'
            toolVersion = '7.6.3'
        }
    )
    previousEventHash = $null
    eventHash = $hashB
}

$evidenceSchemaPath = Join-Path $assetRoot 'evidence-event.schema.json'
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $validEvidenceEvent -SchemaFile $evidenceSchemaPath
) -Message 'Valid evidence event was rejected'

$invalidEvidenceEvent = [ordered]@{}
foreach ($entry in $validEvidenceEvent.GetEnumerator()) {
    $invalidEvidenceEvent[$entry.Key] = $entry.Value
}
$invalidEvidenceEvent['rawOutput'] = 'forbidden'

Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $invalidEvidenceEvent -SchemaFile $evidenceSchemaPath)
) -Message 'Evidence schema accepted rawOutput'

$evidenceFacts = @(
    [ordered]@{ kind = 'TOOL_IDENTITY'; code = 'TOOL_OK'; toolName = 'pwsh' }
    [ordered]@{ kind = 'EXIT_STATUS'; code = 'EXIT_OK'; exitCode = 0 }
    [ordered]@{ kind = 'COUNT'; code = 'COUNT_OK'; count = 1 }
    [ordered]@{ kind = 'STATE'; code = 'STATE_OK'; stateCode = 'READY' }
    [ordered]@{ kind = 'PATH_KIND'; code = 'PATH_OK'; pathKind = 'PROJECT_RELATIVE' }
    [ordered]@{ kind = 'DIGEST'; code = 'DIGEST_OK'; digest = $hashA }
    [ordered]@{ kind = 'ERROR_CODE'; code = 'ERROR_OK'; errorCode = 'NO_ERROR' }
    [ordered]@{ kind = 'CHECK_RESULT'; code = 'CHECK_OK'; result = 'PASS' }
    [ordered]@{ kind = 'REDACTION'; code = 'REDACTION_OK'; outputOmitted = $true; redactionCount = 1 }
)
foreach ($evidenceFact in $evidenceFacts) {
    $factEvent = Copy-JsonValue -Value $validEvidenceEvent
    $factEvent.evidence = @($evidenceFact)
    Assert-Contract -Condition (
        Test-SchemaInstance -Instance $factEvent -SchemaFile $evidenceSchemaPath
    ) -Message ('Valid evidence fact was rejected: {0}' -f $evidenceFact.kind)
}

$crossKindEvidenceEvent = Copy-JsonValue -Value $validEvidenceEvent
$crossKindEvidenceEvent.evidence = @(
    [ordered]@{
        kind = 'COUNT'
        code = 'COUNT_POLLUTED'
        count = 1
        toolName = 'pwsh'
        errorCode = 'NO_ERROR'
    }
)
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $crossKindEvidenceEvent -SchemaFile $evidenceSchemaPath)
) -Message 'Evidence kind accepted fields belonging to other kinds'

$verifierGoEvent = Copy-JsonValue -Value $validEvidenceEvent
$verifierGoEvent.phase = 'DELIVER'
$verifierGoEvent.disposition = 'GO'
$verifierGoEvent.producer = 'VERIFIER'
$verifierGoEvent.evidence = @(
    [ordered]@{
        kind = 'CHECK_RESULT'
        code = 'VERIFICATION_PASSED'
        result = 'PASS'
    }
)
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $verifierGoEvent -SchemaFile $evidenceSchemaPath
) -Message 'Valid verifier GO event was rejected'

$verifierGoWithFail = Copy-JsonValue -Value $verifierGoEvent
$verifierGoWithFail.evidence[0].result = 'FAIL'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $verifierGoWithFail -SchemaFile $evidenceSchemaPath)
) -Message 'Verifier GO event accepted CHECK_RESULT/FAIL'

$runnerGoEvent = Copy-JsonValue -Value $verifierGoEvent
$runnerGoEvent.producer = 'RUNNER'
$runnerGoEventAccepted = Test-SchemaInstance -Instance $runnerGoEvent -SchemaFile $evidenceSchemaPath
Assert-Contract -Condition (-not $runnerGoEventAccepted) -Message 'RUNNER can declare GO'

$verifierNoGoEvent = Copy-JsonValue -Value $verifierGoEvent
$verifierNoGoEvent.disposition = 'NO_GO'
$verifierNoGoEvent.evidence[0].code = 'VERIFICATION_FAILED'
$verifierNoGoEvent.evidence[0].result = 'FAIL'
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $verifierNoGoEvent -SchemaFile $evidenceSchemaPath
) -Message 'Valid verifier NO_GO event was rejected'

$verifierNoGoWithPass = Copy-JsonValue -Value $verifierNoGoEvent
$verifierNoGoWithPass.evidence[0].result = 'PASS'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $verifierNoGoWithPass -SchemaFile $evidenceSchemaPath)
) -Message 'Verifier NO_GO event without CHECK_RESULT/FAIL was accepted'

$sequenceWithoutPreviousHash = Copy-JsonValue -Value $validEvidenceEvent
$sequenceWithoutPreviousHash.sequence = 1
$sequenceWithoutPreviousHash.previousEventHash = $null
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $sequenceWithoutPreviousHash -SchemaFile $evidenceSchemaPath)
) -Message 'sequence greater than zero with null previousEventHash was accepted'

$chainedEvidenceEvent = Copy-JsonValue -Value $validEvidenceEvent
$chainedEvidenceEvent.sequence = 1
$chainedEvidenceEvent.previousEventHash = $hashA
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $chainedEvidenceEvent -SchemaFile $evidenceSchemaPath
) -Message 'Valid chained evidence event was rejected'

$checkResultWithoutResult = Copy-JsonValue -Value $validEvidenceEvent
$checkResultWithoutResult.evidence = @(
    [ordered]@{
        kind = 'CHECK_RESULT'
        code = 'CHECK_FIELD_MISSING'
        toolName = 'pwsh'
    }
)
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $checkResultWithoutResult -SchemaFile $evidenceSchemaPath)
) -Message 'CHECK_RESULT without result was accepted'

$projectState = [ordered]@{
    schemaVersion = '1.1.0'
    projectId = $hashA
    stateVersion = 1
    currentRun = [ordered]@{
        runId = '22222222-2222-4222-8222-222222222222'
        runKind = 'DIAGNOSTIC'
        phase = 'DISCOVER'
        disposition = 'CONTINUE'
        reasonCode = 'RUN_CREATED'
        evidenceRefs = @()
        resumable = $false
        resumeFrom = $null
        attempt = 0
        lease = $null
        planHash = $null
        baselineHash = $null
        approvalId = $null
        lastActionId = $null
    }
    lastEventSequence = -1
    lastEventHash = $null
    updatedAt = '2026-08-11T05:00:00Z'
}

$projectStateSchemaPath = Join-Path $assetRoot 'project-state.schema.json'
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $projectState -SchemaFile $projectStateSchemaPath
) -Message 'Valid project state was rejected'

$leaseState = Copy-JsonValue -Value $projectState
$leaseState.currentRun.runKind = 'CHANGE'
$leaseState.currentRun.phase = 'EXECUTE'
$leaseState.currentRun.planHash = $hashA
$leaseState.currentRun.baselineHash = $hashB
$leaseState.currentRun.approvalId = 'approval-v1.2-b0'
$leaseState.currentRun.lastActionId = 'action-001'
$leaseState.currentRun.lease = [ordered]@{
    ownerProcessId = 100
    ownerProcessStartedAt = '2026-08-11T04:59:00Z'
    hostFingerprint = $hashA
    acquiredAt = '2026-08-11T05:00:00Z'
}
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $leaseState -SchemaFile $projectStateSchemaPath
) -Message 'Valid nested lease project state was rejected'

$duplicateRunIdLeaseState = Copy-JsonValue -Value $leaseState
$duplicateRunIdLeaseState.currentRun.lease | Add-Member -NotePropertyName runId -NotePropertyValue (
    '33333333-3333-4333-8333-333333333333'
)
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $duplicateRunIdLeaseState -SchemaFile $projectStateSchemaPath)
) -Message 'Nested lease accepted a duplicate runId'

$legacyActiveLeaseState = Copy-JsonValue -Value $projectState
$legacyActiveLeaseState | Add-Member -NotePropertyName activeLease -NotePropertyValue $null
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $legacyActiveLeaseState -SchemaFile $projectStateSchemaPath)
) -Message 'Project state accepted legacy top-level activeLease'

$missingLastEventHashState = Copy-JsonValue -Value $projectState
$missingLastEventHashState.lastEventSequence = 0
$missingLastEventHashState.lastEventHash = $null
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $missingLastEventHashState -SchemaFile $projectStateSchemaPath)
) -Message 'Non-negative lastEventSequence with null lastEventHash was accepted'

$validClosedState = Copy-JsonValue -Value $projectState
$validClosedState.currentRun.phase = 'CLOSED'
$validClosedState.currentRun.disposition = 'GO'
$validClosedState.currentRun.resumable = $false
$validClosedState.currentRun.resumeFrom = $null
$validClosedState.currentRun.lease = $null
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $validClosedState -SchemaFile $projectStateSchemaPath
) -Message 'Valid CLOSED/GO non-resumable state was rejected'

$closedContinueState = Copy-JsonValue -Value $validClosedState
$closedContinueState.currentRun.disposition = 'CONTINUE'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $closedContinueState -SchemaFile $projectStateSchemaPath)
) -Message 'CLOSED/CONTINUE was accepted'

$closedResumableState = Copy-JsonValue -Value $validClosedState
$closedResumableState.currentRun.resumable = $true
$closedResumableState.currentRun.resumeFrom = 'DISCOVER'
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $closedResumableState -SchemaFile $projectStateSchemaPath)
) -Message 'CLOSED/resumable true was accepted'

$nonResumableHoldState = Copy-JsonValue -Value $projectState
$nonResumableHoldState.currentRun.disposition = 'HOLD'
$nonResumableHoldState.currentRun.resumable = $false
$nonResumableHoldState.currentRun.resumeFrom = $null
Assert-Contract -Condition (
    -not (Test-SchemaInstance -Instance $nonResumableHoldState -SchemaFile $projectStateSchemaPath)
) -Message 'HOLD without a resume point was accepted'

$transitionEvidenceEvent = Copy-JsonValue -Value $validEvidenceEvent
$transitionEvidenceEvent | Add-Member -NotePropertyName transitionId -NotePropertyValue 't01'
$transitionEvidenceEvent.phase = 'CLASSIFY'
$transitionEvidenceEvent.disposition = 'CONTINUE'
$transitionEvidenceEvent.eventType = 'DISCOVERY_COMPLETED'
$transitionEvidenceEvent.producer = 'PROBE'
$transitionEvidenceEvent.reasonCode = 'DISCOVERY_EVIDENCE_COMPLETE'

$linkedProjectState = Copy-JsonValue -Value $projectState
$linkedProjectState.stateVersion = 2
$linkedProjectState.currentRun.phase = 'CLASSIFY'
$linkedProjectState.currentRun.disposition = 'CONTINUE'
$linkedProjectState.currentRun.reasonCode = 'DISCOVERY_EVIDENCE_COMPLETE'
$linkedProjectState.currentRun.evidenceRefs = @($transitionEvidenceEvent.eventId)
$linkedProjectState.lastEventSequence = $transitionEvidenceEvent.sequence
$linkedProjectState.lastEventHash = $transitionEvidenceEvent.eventHash
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $transitionEvidenceEvent -SchemaFile $evidenceSchemaPath
) -Message 'Valid transition evidence event was rejected by schema'
Assert-Contract -Condition (
    Test-SchemaInstance -Instance $linkedProjectState -SchemaFile $projectStateSchemaPath
) -Message 'Valid event-linked project state was rejected by schema'
$firstTransitionParameters = @{
    PreviousState = $projectState
    NextState = $linkedProjectState
    Event = $transitionEvidenceEvent
    StateMachine = $machine
}
$firstTransitionAccepted = Test-StateTransitionEventConsistency @firstTransitionParameters
Assert-Contract -Condition $firstTransitionAccepted -Message 'Valid state transition event failed semantic validation'

$forgedEvidenceReferenceState = Copy-JsonValue -Value $linkedProjectState
$forgedEvidenceReferenceState.currentRun.evidenceRefs = @(
    'forged-extra-ref'
    $transitionEvidenceEvent.eventId
)
$forgedEvidenceReferenceParameters = @{
    PreviousState = $projectState
    NextState = $forgedEvidenceReferenceState
    Event = $transitionEvidenceEvent
    StateMachine = $machine
}
$evidenceRefInjectionAccepted = (
    (Test-SchemaInstance -Instance $forgedEvidenceReferenceState -SchemaFile $projectStateSchemaPath) -and
    (Test-StateTransitionEventConsistency @forgedEvidenceReferenceParameters)
)
Assert-Contract -Condition (-not $evidenceRefInjectionAccepted) -Message (
    'State transition accepted an injected evidence reference'
)

$contradictoryProjectState = Copy-JsonValue -Value $linkedProjectState
$contradictoryProjectState.currentRun.runId = '33333333-3333-4333-8333-333333333333'
$contradictoryTransitionParameters = @{
    PreviousState = $projectState
    NextState = $contradictoryProjectState
    Event = $transitionEvidenceEvent
    StateMachine = $machine
}
$contradictoryProjectStateAccepted = (
    (Test-SchemaInstance -Instance $contradictoryProjectState -SchemaFile $projectStateSchemaPath) -and
    (Test-StateTransitionEventConsistency @contradictoryTransitionParameters)
)
Assert-Contract -Condition (-not $contradictoryProjectStateAccepted) -Message (
    'Cross-record inconsistent project state was accepted'
)

$forgedActorEvent = Copy-JsonValue -Value $transitionEvidenceEvent
$forgedActorEvent.producer = 'RUNNER'
$forgedActorParameters = @{
    PreviousState = $projectState
    NextState = $linkedProjectState
    Event = $forgedActorEvent
    StateMachine = $machine
}
$forgedActorAccepted = (
    (Test-SchemaInstance -Instance $forgedActorEvent -SchemaFile $evidenceSchemaPath) -and
    (Test-StateTransitionEventConsistency @forgedActorParameters)
)
Assert-Contract -Condition (-not $forgedActorAccepted) -Message 'Transition actor was not bound to event producer'

$secondTransitionEvent = Copy-JsonValue -Value $validEvidenceEvent
$secondTransitionEvent | Add-Member -NotePropertyName transitionId -NotePropertyValue 't04'
$secondTransitionEvent.eventId = '44444444-4444-4444-8444-444444444444'
$secondTransitionEvent.sequence = 1
$secondTransitionEvent.previousEventHash = $linkedProjectState.lastEventHash
$secondTransitionEvent.eventHash = $hashA
$secondTransitionEvent.phase = 'DELIVER'
$secondTransitionEvent.disposition = 'CONTINUE'
$secondTransitionEvent.eventType = 'CLASSIFICATION_DIAGNOSTIC_COMPLETED'
$secondTransitionEvent.producer = 'CLASSIFIER'
$secondTransitionEvent.reasonCode = 'DIAGNOSTIC_EVIDENCE_COMPLETE'
$secondProjectState = Copy-JsonValue -Value $linkedProjectState
$secondProjectState.stateVersion = 3
$secondProjectState.currentRun.phase = 'DELIVER'
$secondProjectState.currentRun.disposition = 'CONTINUE'
$secondProjectState.currentRun.reasonCode = 'DIAGNOSTIC_EVIDENCE_COMPLETE'
$secondProjectState.currentRun.evidenceRefs = @(
    $linkedProjectState.currentRun.evidenceRefs
    $secondTransitionEvent.eventId
)
$secondProjectState.lastEventSequence = $secondTransitionEvent.sequence
$secondProjectState.lastEventHash = $secondTransitionEvent.eventHash
$secondTransitionParameters = @{
    PreviousState = $linkedProjectState
    NextState = $secondProjectState
    Event = $secondTransitionEvent
    StateMachine = $machine
}
Assert-Contract -Condition (
    (Test-SchemaInstance -Instance $secondTransitionEvent -SchemaFile $evidenceSchemaPath) -and
    (Test-SchemaInstance -Instance $secondProjectState -SchemaFile $projectStateSchemaPath) -and
    (Test-StateTransitionEventConsistency @secondTransitionParameters)
) -Message 'Valid consecutive state transition event failed semantic validation'

$replayedEventIdEvent = Copy-JsonValue -Value $secondTransitionEvent
$replayedEventIdEvent.eventId = $transitionEvidenceEvent.eventId
$replayedEventIdState = Copy-JsonValue -Value $secondProjectState
$replayedEventIdState.currentRun.evidenceRefs = @($linkedProjectState.currentRun.evidenceRefs)
$replayedEventIdParameters = @{
    PreviousState = $linkedProjectState
    NextState = $replayedEventIdState
    Event = $replayedEventIdEvent
    StateMachine = $machine
}
$eventIdReplayAccepted = (
    (Test-SchemaInstance -Instance $replayedEventIdEvent -SchemaFile $evidenceSchemaPath) -and
    (Test-SchemaInstance -Instance $replayedEventIdState -SchemaFile $projectStateSchemaPath) -and
    (Test-StateTransitionEventConsistency @replayedEventIdParameters)
)
Assert-Contract -Condition (-not $eventIdReplayAccepted) -Message (
    'State transition accepted an already referenced eventId without appending a new reference'
)

$skippedSequenceEvent = Copy-JsonValue -Value $secondTransitionEvent
$skippedSequenceEvent.sequence = 2
$skippedSequenceState = Copy-JsonValue -Value $secondProjectState
$skippedSequenceState.lastEventSequence = 2
$skippedSequenceParameters = @{
    PreviousState = $linkedProjectState
    NextState = $skippedSequenceState
    Event = $skippedSequenceEvent
    StateMachine = $machine
}
$skippedSequenceAccepted = (
    (Test-SchemaInstance -Instance $skippedSequenceEvent -SchemaFile $evidenceSchemaPath) -and
    (Test-SchemaInstance -Instance $skippedSequenceState -SchemaFile $projectStateSchemaPath) -and
    (Test-StateTransitionEventConsistency @skippedSequenceParameters)
)
Assert-Contract -Condition (-not $skippedSequenceAccepted) -Message 'Event sequence gap was accepted'

$skillPath = Join-Path $skillRoot 'SKILL.md'
$skillLines = @(Get-Content -LiteralPath $skillPath -Encoding utf8)
Assert-Contract -Condition ($skillLines.Count -gt 4) -Message 'SKILL.md is unexpectedly short'
Assert-Contract -Condition ($skillLines[0] -eq '---') -Message 'SKILL.md frontmatter does not start correctly'

$frontmatterEnd = -1
for ($lineIndex = 1; $lineIndex -lt $skillLines.Count; $lineIndex++) {
    if ($skillLines[$lineIndex] -eq '---') {
        $frontmatterEnd = $lineIndex
        break
    }
}
Assert-Contract -Condition ($frontmatterEnd -gt 1) -Message 'SKILL.md frontmatter does not close'

if ($frontmatterEnd -gt 1) {
    $frontmatterKeys = @(
        $skillLines[1..($frontmatterEnd - 1)] |
            ForEach-Object { ($_ -split ':', 2)[0].Trim() }
    )
    Assert-Contract -Condition (
        $frontmatterKeys.Count -eq 2 -and
        $frontmatterKeys -contains 'name' -and
        $frontmatterKeys -contains 'description'
    ) -Message 'SKILL.md frontmatter must contain only name and description'
}

$skillText = Get-Content -LiteralPath $skillPath -Raw -Encoding utf8
Assert-Contract -Condition (-not $skillText.Contains('TODO')) -Message 'SKILL.md still contains TODO text'
Assert-Contract -Condition (
    $skillText.Contains('scripts/invoke-diagnostics.ps1') -and
    $skillText.Contains('assets/diagnostic-report.schema.json') -and
    $skillText.Contains('scripts/invoke-preflight.ps1') -and
    $skillText.Contains('assets/preflight-report.schema.json') -and
    $skillText.Contains('scripts/validate-diagnostic-protocol.ps1') -and
    $skillText.Contains('assets/diagnostic-registry.v1.json') -and
    $skillText.Contains('scripts/get-resolution-guidance.ps1') -and
    $skillText.Contains('assets/resolution-catalog.v1.json') -and
    $skillText.Contains('scripts/validate-resolution-catalog.ps1') -and
    $skillText.Contains('scripts/match-resolution-contexts.ps1') -and
    $skillText.Contains('assets/resolution-context-match-report.schema.json') -and
    $skillText.Contains('scripts/validate-resolution-context-match.ps1') -and
    $skillText.Contains('V1.10-B1-CW0') -and
    $skillText.Contains('CodexTask')
) -Message 'SKILL.md does not route preflight, diagnostics, C0b/F0/CW0 guidance and validation'

foreach ($diagnosticScriptName in @(
    'probe-host.ps1',
    'check-dependencies.ps1',
    'check-encoding.ps1',
    'check-powershell-semantics.ps1',
    'check-project-readiness.ps1',
    'invoke-diagnostics.ps1',
    'invoke-preflight.ps1',
    'validate-diagnostic-protocol.ps1',
    'get-resolution-guidance.ps1',
    'validate-resolution-catalog.ps1',
    'validate-resolution-context-match.ps1',
    'match-resolution-contexts.ps1'
)) {
    $diagnosticScriptPath = Join-Path $skillRoot ('scripts\{0}' -f $diagnosticScriptName)
    $parseTokens = $null
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile(
        $diagnosticScriptPath,
        [ref]$parseTokens,
        [ref]$parseErrors
    )
    Assert-Contract -Condition ($parseErrors.Count -eq 0) -Message (
        'Diagnostic script has PowerShell parse errors: {0}' -f $diagnosticScriptName
    )
}

$codexHandoffContractPath = Join-Path $projectRoot `
    'tests\contracts\validate-codex-windows-handoff.ps1'
$codexHandoffTokens = $null
$codexHandoffErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile(
    $codexHandoffContractPath,
    [ref]$codexHandoffTokens,
    [ref]$codexHandoffErrors
)
Assert-Contract -Condition ($codexHandoffErrors.Count -eq 0) -Message (
    'Codex Windows handoff contract has PowerShell parse errors'
)

$openAiPath = Join-Path $skillRoot 'agents\openai.yaml'
$openAiText = Get-Content -LiteralPath $openAiPath -Raw -Encoding utf8
Assert-Contract -Condition (
    $openAiText -match '(?m)^\s*allow_implicit_invocation:\s*false\s*$'
) -Message 'Implicit invocation is not disabled'
Assert-Contract -Condition (
    $openAiText.Contains('$ship-ai-project-safely') -and
    $openAiText.Contains('CodexTask')
) -Message 'default_prompt does not explicitly route the skill to CodexTask'

$readmeText = Get-Content -LiteralPath (Join-Path $projectRoot 'README.md') `
    -Raw -Encoding utf8
Assert-Contract -Condition (
    $readmeText.Contains('V1.10-B1-CW0') -and
    $readmeText.Contains('CodexTask') -and
    $readmeText.Contains('validate-codex-windows-handoff.ps1')
) -Message 'README does not expose the CW0 version, output, and contract test'

$shortDescriptionMatch = [regex]::Match(
    $openAiText,
    '(?m)^\s*short_description:\s*"([^"]+)"\s*$'
)
Assert-Contract -Condition ($shortDescriptionMatch.Success) -Message 'short_description is missing or unquoted'
if ($shortDescriptionMatch.Success) {
    $descriptionLength = $shortDescriptionMatch.Groups[1].Value.Length
    Assert-Contract -Condition (
        $descriptionLength -ge 25 -and $descriptionLength -le 64
    ) -Message ('short_description length is outside 25-64 characters: {0}' -f $descriptionLength)
}

foreach ($relativeFile in $expectedFiles) {
    $absoluteFile = Join-Path $projectRoot $relativeFile
    $fileBytes = [System.IO.File]::ReadAllBytes($absoluteFile)
    $hasUtf8Bom = (
        $fileBytes.Length -ge 3 -and
        $fileBytes[0] -eq 0xEF -and
        $fileBytes[1] -eq 0xBB -and
        $fileBytes[2] -eq 0xBF
    )
    Assert-Contract -Condition (-not $hasUtf8Bom) -Message ('UTF-8 BOM is not allowed: {0}' -f $relativeFile)

    try {
        $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
        $null = $strictUtf8.GetString($fileBytes)
    }
    catch {
        Add-ContractFailure -Message ('File is not strict UTF-8: {0}' -f $relativeFile)
    }
}

$finalFileObjects = @(
    Get-ChildItem -LiteralPath $projectRoot -Recurse -File -Force |
        Where-Object { -not (Test-IsGitMetadataPath -ProjectRoot $projectRoot -CandidatePath $_.FullName) }
)
$finalFiles = @(
    $finalFileObjects |
        ForEach-Object {
            [System.IO.Path]::GetRelativePath($projectRoot, $_.FullName).Replace('\', '/')
        } |
        Sort-Object
)
$testRunFileDifference = Compare-Object -ReferenceObject $actualFiles -DifferenceObject $finalFiles
Assert-Contract -Condition ($null -eq $testRunFileDifference) -Message 'Contract test changed the project file set'

foreach ($relativePath in $expectedFiles) {
    $absolutePath = Join-Path $projectRoot $relativePath
    $finalHash = (Get-FileHash -LiteralPath $absolutePath -Algorithm SHA256).Hash
    Assert-Contract -Condition (
        $initialFileHashes.ContainsKey($relativePath) -and
        $initialFileHashes[$relativePath] -eq $finalHash
    ) -Message ('Contract test changed file bytes: {0}' -f $relativePath)
}

$regressions = [ordered]@{
    ApprovalHoldCanMatchExecute = [bool]$approvalHoldCanMatchExecute
    VerificationFailureCanReachGo = [bool]$verificationFailureCanReachGo
    RunnerGoEventAccepted = [bool]$runnerGoEventAccepted
    LowNeedsFixRuleAccepted = [bool]$lowNeedsFixRuleAccepted
    ContradictoryProjectStateAccepted = [bool]$contradictoryProjectStateAccepted
    GithubPathWronglyExcluded = [bool]$githubPathWronglyExcluded
    EvidenceRefInjectionAccepted = [bool]$evidenceRefInjectionAccepted
    EventIdReplayAccepted = [bool]$eventIdReplayAccepted
}

if ($failures.Count -gt 0) {
    [pscustomobject]@{
        ok = $false
        contractVersion = 'V1.10-B1-CW0'
        failureCount = $failures.Count
        failures = @($failures)
        regressions = $regressions
    } | ConvertTo-Json -Depth 8
    exit 1
}

[pscustomobject]@{
    ok = $true
    contractVersion = 'V1.10-B1-CW0'
    validatedFileCount = $actualFiles.Count
    transitionCount = $machine.transitions.Count
    schemaCount = $schemaFiles.Count
    regressions = $regressions
    standardSkillValidator = 'NOT_RUN_BY_THIS_CONTRACT'
} | ConvertTo-Json -Depth 8
exit 0
