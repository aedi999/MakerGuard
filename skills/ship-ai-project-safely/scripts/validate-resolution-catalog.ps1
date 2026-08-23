Set-StrictMode -Version Latest

$script:MakerGuardResolutionAssetsDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'assets'
$script:MakerGuardResolutionContextCache = $null

function Assert-MakerGuardResolutionCondition {
    [CmdletBinding()]
    param([Parameter(Mandatory)][bool]$Condition)

    if (-not $Condition) {
        throw 'RESOLUTION_CATALOG_INVALID'
    }
}

function Test-MakerGuardResolutionSetEqual {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Left = @(),
        [AllowEmptyCollection()][object[]]$Right = @()
    )

    $leftSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($value in @($Left)) {
        if (-not $leftSet.Add([string]$value)) {
            return $false
        }
    }
    $rightSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($value in @($Right)) {
        if (-not $rightSet.Add([string]$value)) {
            return $false
        }
    }
    return $leftSet.SetEquals($rightSet)
}

function Test-MakerGuardResolutionObjectEqual {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Left,
        [Parameter(Mandatory)][object]$Right
    )

    $leftJson = $Left | ConvertTo-Json -Depth 100 -Compress
    $rightJson = $Right | ConvertTo-Json -Depth 100 -Compress
    return $leftJson -ceq $rightJson
}

function Get-MakerGuardResolutionCodeKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourceSurface,
        [Parameter(Mandatory)][string]$Code
    )

    return '{0}|{1}' -f $SourceSurface, $Code
}

function Get-MakerGuardResolutionJsonAsset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(1, 1048576)][int]$MaxBytes
    )

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    Assert-MakerGuardResolutionCondition -Condition (-not $item.PSIsContainer)
    Assert-MakerGuardResolutionCondition -Condition (
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0
    )
    Assert-MakerGuardResolutionCondition -Condition ($item.Length -le $MaxBytes)

    $bytes = [System.IO.File]::ReadAllBytes($item.FullName)
    Assert-MakerGuardResolutionCondition -Condition ($bytes.Length -le $MaxBytes)
    $hasUtf8Bom = $bytes.Length -ge 3 -and
        $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    Assert-MakerGuardResolutionCondition -Condition (-not $hasUtf8Bom)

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

function ConvertTo-MakerGuardResolutionLengthField {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Value
    )

    $byteLength = [System.Text.Encoding]::UTF8.GetByteCount($Value)
    return '{0}={1}:{2}' -f $Name, $byteLength, $Value
}

function Get-MakerGuardResolutionLinkedActionCanonicalValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$LinkedAction)

    return @(
        ConvertTo-MakerGuardResolutionLengthField -Name 'actionId' -Value ([string]$LinkedAction.actionId)
        ConvertTo-MakerGuardResolutionLengthField -Name 'actionReasonCode' -Value ([string]$LinkedAction.actionReasonCode)
        ConvertTo-MakerGuardResolutionLengthField -Name 'category' -Value ([string]$LinkedAction.category)
        ConvertTo-MakerGuardResolutionLengthField -Name 'requirement' -Value ([string]$LinkedAction.requirement)
        ConvertTo-MakerGuardResolutionLengthField -Name 'artifact' -Value ([string]$LinkedAction.artifact)
    ) -join '|'
}

function Get-MakerGuardResolutionContextCanonicalValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$EmissionContext)

    $parts = [System.Collections.Generic.List[string]]::new()
    [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'kind' -Value ([string]$EmissionContext.kind)))
    [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'sourceSurface' -Value ([string]$EmissionContext.sourceSurface)))
    [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'code' -Value ([string]$EmissionContext.code)))

    switch ([string]$EmissionContext.kind) {
        'PREFLIGHT_CHECK' {
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'checkId' -Value ([string]$EmissionContext.checkId)))
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'category' -Value ([string]$EmissionContext.category)))
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'reportStatus' -Value ([string]$EmissionContext.reportStatus)))
            $linkedActions = [string[]]@(
                @($EmissionContext.linkedActions) |
                    ForEach-Object { Get-MakerGuardResolutionLinkedActionCanonicalValue -LinkedAction $_ } |
                    Sort-Object -CaseSensitive
            )
            $linkedValue = $linkedActions -join ';'
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'linkedActions' -Value $linkedValue))
        }
        'PREFLIGHT_ACTION' {
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'actionId' -Value ([string]$EmissionContext.actionId)))
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'category' -Value ([string]$EmissionContext.category)))
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'requirement' -Value ([string]$EmissionContext.requirement)))
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'artifact' -Value ([string]$EmissionContext.artifact)))
        }
        'DIAGNOSTIC' {
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'category' -Value ([string]$EmissionContext.category)))
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'severity' -Value ([string]$EmissionContext.severity)))
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'issueKind' -Value ([string]$EmissionContext.issueKind)))
            $locations = [string[]]@(
                @($EmissionContext.allowedReportLocations) | Sort-Object -CaseSensitive
            )
            $locationValue = $locations -join ','
            [void]$parts.Add((ConvertTo-MakerGuardResolutionLengthField -Name 'allowedReportLocations' -Value $locationValue))
        }
        'INVOCATION_ERROR' {
            # The common fields above are the complete invocation-error tuple.
        }
        default {
            throw 'RESOLUTION_CATALOG_INVALID'
        }
    }
    return @($parts) -join '|'
}

function Get-MakerGuardResolutionContextId {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$EmissionContext)

    $canonical = Get-MakerGuardResolutionContextCanonicalValue -EmissionContext $EmissionContext
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($canonical)
    $hash = [System.Security.Cryptography.SHA256]::HashData($bytes)
    return 'CTX_{0}' -f [System.Convert]::ToHexString($hash)
}

function Get-MakerGuardResolutionEffectiveRequirement {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$EmissionContext)

    switch ([string]$EmissionContext.kind) {
        'PREFLIGHT_CHECK' {
            if ($EmissionContext.reportStatus -in @('PASS', 'NOT_APPLICABLE')) {
                return 'NONE'
            }
            if ($EmissionContext.reportStatus -eq 'GUIDANCE') {
                return 'OPTIONAL'
            }
            return 'REQUIRED'
        }
        'PREFLIGHT_ACTION' {
            if ($EmissionContext.requirement -eq 'GUIDANCE') {
                return 'OPTIONAL'
            }
            return 'REQUIRED'
        }
        'DIAGNOSTIC' {
            if ($EmissionContext.severity -eq 'INFO') {
                return 'OPTIONAL'
            }
            return 'REQUIRED'
        }
        'INVOCATION_ERROR' {
            return 'REQUIRED'
        }
        default {
            throw 'RESOLUTION_CATALOG_INVALID'
        }
    }
}

function Test-MakerGuardResolutionSafeText {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text) -or $Text -match '[\r\n]') {
        return $false
    }
    $forbiddenPatterns = @(
        '(?i)\b(?:https?|ftp)://|www\.',
        '(?i)(?:^|[\s(])(?:[A-Z]:[\\/]|\\\\[A-Za-z0-9])',
        '`',
        '\$(?:env:)?[A-Za-z_]',
        '%[A-Za-z_][A-Za-z0-9_]*%',
        '(?:^|\s)--?[A-Za-z][A-Za-z0-9-]*(?:\s|$)',
        '(?i)(?:^|\s)(?:pwsh(?:\.exe)?|powershell(?:\.exe)?|cmd(?:\.exe)?|bash|sh|curl(?:\.exe)?|wget|npm|npx|node(?:\.exe)?|git(?:\.exe)?|python(?:\.exe)?|java(?:\.exe)?|docker|wsl(?:\.exe)?|winget|choco|scoop)\s+(?:[-./]|[A-Za-z]:)',
        '(?i)(?:^|\s)(?:npm|npx)\s+(?:install|ci|run|exec|test|build|update|audit)\b',
        '(?i)(?:^|\s)git\s+(?:add|branch|checkout|clone|commit|diff|fetch|log|merge|pull|push|reset|restore|status|switch)\b',
        '(?i)(?:^|\s)(?:docker|winget|choco|scoop)\s+(?:build|install|pull|push|run|update)\b',
        '(?:&&|\|\||\||>|<)',
        '(?i)\b(?:Invoke-Expression|Start-Process|Set-ExecutionPolicy|RunAs|sudo)\b',
        '以管理员身份运行',
        '--%',
        '(?i)\blatest\b|最新版'
    )
    foreach ($pattern in $forbiddenPatterns) {
        if ($Text -match $pattern) {
            return $false
        }
    }
    return $true
}

function Assert-MakerGuardResolutionCatalogSemantics {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Registry,
        [Parameter(Mandatory)][object]$Catalog
    )

    $codeEntries = @($Registry.codeEntries)
    $actionEntries = @($Registry.actionEntries)
    $emissionContexts = @($Registry.emissionContexts)
    $codeExplanations = @($Catalog.codeExplanations)
    $actionExplanations = @($Catalog.actionExplanations)
    $treatments = @($Catalog.treatmentDefinitions)
    $bindings = @($Catalog.contextBindings)

    Assert-MakerGuardResolutionCondition -Condition ($Registry.registryVersion -eq 'V1.9-B1-C0a')
    Assert-MakerGuardResolutionCondition -Condition ($Registry.executionAvailability -eq 'NOT_IMPLEMENTED')
    Assert-MakerGuardResolutionCondition -Condition ($Catalog.catalogVersion -eq 'V1.9-B1-C0b')
    Assert-MakerGuardResolutionCondition -Condition ($Catalog.registryVersion -eq $Registry.registryVersion)
    Assert-MakerGuardResolutionCondition -Condition ($Catalog.executionAvailability -eq 'NOT_IMPLEMENTED')
    Assert-MakerGuardResolutionCondition -Condition (
        $codeEntries.Count -eq 218 -and
        $actionEntries.Count -eq 30 -and
        $emissionContexts.Count -eq 269 -and
        $codeExplanations.Count -eq 218 -and
        $actionExplanations.Count -eq 30 -and
        $bindings.Count -eq 269 -and
        $treatments.Count -ge 1 -and
        $treatments.Count -le 256
    )
    Assert-MakerGuardResolutionCondition -Condition (
        $Catalog.declaredCounts.codeExplanations -eq $codeExplanations.Count -and
        $Catalog.declaredCounts.actionExplanations -eq $actionExplanations.Count -and
        $Catalog.declaredCounts.contextBindings -eq $bindings.Count -and
        $Catalog.declaredCounts.treatmentDefinitions -eq $treatments.Count
    )

    $codeEntryByKey = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($entry in $codeEntries) {
        $key = Get-MakerGuardResolutionCodeKey -SourceSurface $entry.sourceSurface -Code $entry.code
        Assert-MakerGuardResolutionCondition -Condition ($codeEntryByKey.TryAdd($key, $entry))
    }

    $codeExplanationByKey = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($explanation in $codeExplanations) {
        $key = Get-MakerGuardResolutionCodeKey -SourceSurface $explanation.sourceSurface -Code $explanation.code
        Assert-MakerGuardResolutionCondition -Condition ($codeExplanationByKey.TryAdd($key, $explanation))
        Assert-MakerGuardResolutionCondition -Condition ($codeEntryByKey.ContainsKey($key))
        Assert-MakerGuardResolutionCondition -Condition (
            Test-MakerGuardResolutionSetEqual `
                -Left @($explanation.categories) `
                -Right @($codeEntryByKey[$key].categories)
        )
        Assert-MakerGuardResolutionCondition -Condition (
            $explanation.problemSummary.Contains(
                [string]$explanation.code,
                [System.StringComparison]::Ordinal
            )
        )
        Assert-MakerGuardResolutionCondition -Condition (
            (Test-MakerGuardResolutionSafeText -Text $explanation.problemSummary) -and
            (Test-MakerGuardResolutionSafeText -Text $explanation.whyThisHappens)
        )
        if (
            $explanation.code.EndsWith('_UNSPECIFIED', [System.StringComparison]::Ordinal) -or
            $explanation.code.EndsWith('_NOT_DECLARED', [System.StringComparison]::Ordinal)
        ) {
            Assert-MakerGuardResolutionCondition -Condition (
                $explanation.whyThisHappens.Contains(
                    '不能替开发者猜测',
                    [System.StringComparison]::Ordinal
                ) -and
                -not $explanation.whyThisHappens.Contains(
                    '足够的只读证据',
                    [System.StringComparison]::Ordinal
                ) -and
                -not $explanation.whyThisHappens.Contains(
                    '处于可接受状态',
                    [System.StringComparison]::Ordinal
                )
            )
        }
    }
    Assert-MakerGuardResolutionCondition -Condition (
        Test-MakerGuardResolutionSetEqual `
            -Left @($codeEntryByKey.Keys) `
            -Right @($codeExplanationByKey.Keys)
    )

    $actionIdSet = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($entry in $actionEntries) {
        Assert-MakerGuardResolutionCondition -Condition ($actionIdSet.Add([string]$entry.actionId))
    }
    $actionExplanationById = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($explanation in $actionExplanations) {
        Assert-MakerGuardResolutionCondition -Condition (
            $actionExplanationById.TryAdd([string]$explanation.actionId, $explanation)
        )
        Assert-MakerGuardResolutionCondition -Condition ($actionIdSet.Contains([string]$explanation.actionId))
        Assert-MakerGuardResolutionCondition -Condition (
            Test-MakerGuardResolutionSafeText -Text $explanation.plainLanguage
        )
    }
    Assert-MakerGuardResolutionCondition -Condition (
        Test-MakerGuardResolutionSetEqual `
            -Left @($actionIdSet) `
            -Right @($actionExplanationById.Keys)
    )

    $treatmentById = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    $treatmentByAppliesKey = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($treatment in $treatments) {
        Assert-MakerGuardResolutionCondition -Condition (
            $treatmentById.TryAdd([string]$treatment.treatmentId, $treatment)
        )
        Assert-MakerGuardResolutionCondition -Condition (
            (Test-MakerGuardResolutionSafeText -Text $treatment.title) -and
            (Test-MakerGuardResolutionSafeText -Text $treatment.developerOutcome)
        )
        foreach ($step in @($treatment.steps)) {
            Assert-MakerGuardResolutionCondition -Condition (
                Test-MakerGuardResolutionSafeText -Text $step.explanation
            )
        }
        if ($treatment.PSObject.Properties.Name -contains 'manualReason') {
            Assert-MakerGuardResolutionCondition -Condition (
                Test-MakerGuardResolutionSafeText -Text $treatment.manualReason
            )
        }

        $appliesKey = if ($treatment.appliesTo.kind -eq 'ACTION') {
            Assert-MakerGuardResolutionCondition -Condition (
                $actionIdSet.Contains([string]$treatment.appliesTo.actionId)
            )
            'ACTION|{0}' -f $treatment.appliesTo.actionId
        }
        else {
            $codeKey = Get-MakerGuardResolutionCodeKey `
                -SourceSurface $treatment.appliesTo.sourceSurface `
                -Code $treatment.appliesTo.code
            Assert-MakerGuardResolutionCondition -Condition ($codeEntryByKey.ContainsKey($codeKey))
            Assert-MakerGuardResolutionCondition -Condition (
                $treatment.appliesTo.sourceSurface -ne 'PREFLIGHT_REASON'
            )
            'CODE|{0}' -f $codeKey
        }
        Assert-MakerGuardResolutionCondition -Condition (
            $treatmentByAppliesKey.TryAdd($appliesKey, $treatment)
        )

        Assert-MakerGuardResolutionCondition -Condition (
            $treatment.versionPolicy.allowAutomaticUpgrade -eq $false -and
            $treatment.versionPolicy.allowAutomaticDowngrade -eq $false -and
            $treatment.versionPolicy.latestAllowed -eq $false
        )
        if ($treatment.versionPolicy.mode -eq 'NOT_APPLICABLE') {
            Assert-MakerGuardResolutionCondition -Condition (@($treatment.versionPolicy.sourcePriority).Count -eq 0)
        }
        else {
            Assert-MakerGuardResolutionCondition -Condition (@($treatment.versionPolicy.sourcePriority).Count -ge 1)
        }

        if ($treatment.handlingMode -eq 'AUTOMATION_CANDIDATE') {
            Assert-MakerGuardResolutionCondition -Condition (
                $treatment.futureRiskLevel -ne 'RED' -and
                $treatment.approvalPolicy -eq 'VERSIONED_REQUIRED' -and
                $treatment.reversibility -eq 'PROVEN' -and
                $treatment.rollback.strategy -eq 'RESTORE_BASELINE' -and
                $treatment.rollback.evidence -eq 'BASELINE_REQUIRED' -and
                @($treatment.expectedArtifactClasses).Count -ge 1 -and
                @($treatment.verificationIntents).Count -ge 1 -and
                @($treatment.stopConditions).Count -ge 1 -and
                -not ($treatment.PSObject.Properties.Name -contains 'manualReason')
            )
        }
        if ($treatment.handlingMode -eq 'USER_DECISION_REQUIRED') {
            Assert-MakerGuardResolutionCondition -Condition (
                $treatment.futureRiskLevel -eq 'GREEN' -and
                $treatment.approvalPolicy -eq 'ITEMIZED_REQUIRED' -and
                $treatment.reversibility -eq 'NOT_APPLICABLE' -and
                $treatment.rollback.strategy -eq 'NOT_APPLICABLE' -and
                $treatment.rollback.evidence -eq 'NO_MUTATION' -and
                (Test-MakerGuardResolutionSetEqual `
                    -Left @($treatment.expectedArtifactClasses) `
                    -Right @('USER_DECISION_RECORD'))
            )
        }
        if ($treatment.handlingMode -in @('MANUAL_REQUIRED', 'UNSUPPORTED')) {
            Assert-MakerGuardResolutionCondition -Condition (
                $treatment.PSObject.Properties.Name -contains 'manualReason'
            )
        }
        if ($treatment.futureRiskLevel -eq 'RED') {
            Assert-MakerGuardResolutionCondition -Condition (
                $treatment.handlingMode -in @('MANUAL_REQUIRED', 'UNSUPPORTED') -and
                $treatment.approvalPolicy -eq 'ITEMIZED_REQUIRED'
            )
        }
    }

    foreach ($actionExplanation in $actionExplanations) {
        Assert-MakerGuardResolutionCondition -Condition (
            $treatmentById.ContainsKey([string]$actionExplanation.treatmentId)
        )
        $actionTreatment = $treatmentById[[string]$actionExplanation.treatmentId]
        Assert-MakerGuardResolutionCondition -Condition (
            $actionTreatment.appliesTo.kind -eq 'ACTION' -and
            $actionTreatment.appliesTo.actionId -eq $actionExplanation.actionId
        )
        $matchingActionContexts = @(
            $emissionContexts |
                Where-Object {
                    $_.kind -eq 'PREFLIGHT_ACTION' -and
                    $_.actionId -ceq $actionExplanation.actionId
                }
        )
        Assert-MakerGuardResolutionCondition -Condition ($matchingActionContexts.Count -ge 1)
    }

    $registryContextCanonicals = @(
        $emissionContexts |
            ForEach-Object { Get-MakerGuardResolutionContextCanonicalValue -EmissionContext $_ }
    )
    $bindingCanonicals = @(
        $bindings |
            ForEach-Object { Get-MakerGuardResolutionContextCanonicalValue -EmissionContext $_.emissionContext }
    )
    Assert-MakerGuardResolutionCondition -Condition (
        Test-MakerGuardResolutionSetEqual -Left $registryContextCanonicals -Right $bindingCanonicals
    )

    $bindingByContextId = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    $referencedTreatmentIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    $requirementsByCodeKey = @{}
    foreach ($binding in $bindings) {
        Assert-MakerGuardResolutionCondition -Condition (
            $bindingByContextId.TryAdd([string]$binding.contextId, $binding)
        )
        $expectedContextId = Get-MakerGuardResolutionContextId -EmissionContext $binding.emissionContext
        $expectedRequirement = Get-MakerGuardResolutionEffectiveRequirement -EmissionContext $binding.emissionContext
        Assert-MakerGuardResolutionCondition -Condition (
            $binding.contextId -ceq $expectedContextId -and
            $binding.effectiveRequirement -ceq $expectedRequirement
        )

        $codeKey = Get-MakerGuardResolutionCodeKey `
            -SourceSurface $binding.emissionContext.sourceSurface `
            -Code $binding.emissionContext.code
        Assert-MakerGuardResolutionCondition -Condition ($codeEntryByKey.ContainsKey($codeKey))
        if (-not $requirementsByCodeKey.ContainsKey($codeKey)) {
            $requirementsByCodeKey[$codeKey] = [System.Collections.Generic.List[string]]::new()
        }
        [void]$requirementsByCodeKey[$codeKey].Add([string]$expectedRequirement)

        if ($expectedRequirement -eq 'NONE') {
            Assert-MakerGuardResolutionCondition -Condition (
                $binding.PSObject.Properties.Name -contains 'noActionReason' -and
                -not ($binding.PSObject.Properties.Name -contains 'treatmentIds') -and
                (Test-MakerGuardResolutionSafeText -Text $binding.noActionReason)
            )
            continue
        }

        Assert-MakerGuardResolutionCondition -Condition (
            $binding.PSObject.Properties.Name -contains 'treatmentIds' -and
            -not ($binding.PSObject.Properties.Name -contains 'noActionReason') -and
            @($binding.treatmentIds).Count -ge 1 -and
            @($binding.treatmentIds).Count -le 4
        )
        foreach ($treatmentId in @($binding.treatmentIds)) {
            Assert-MakerGuardResolutionCondition -Condition (
                $treatmentById.ContainsKey([string]$treatmentId)
            )
            [void]$referencedTreatmentIds.Add([string]$treatmentId)
        }

        $expectedTreatmentIds = switch ([string]$binding.emissionContext.kind) {
            'PREFLIGHT_ACTION' {
                @($actionExplanationById[[string]$binding.emissionContext.actionId].treatmentId)
            }
            'PREFLIGHT_CHECK' {
                @(
                    @($binding.emissionContext.linkedActions) |
                        ForEach-Object { $actionExplanationById[[string]$_.actionId].treatmentId } |
                        Sort-Object -Unique -CaseSensitive
                )
            }
            'DIAGNOSTIC' {
                @($treatmentByAppliesKey['CODE|{0}' -f $codeKey].treatmentId)
            }
            'INVOCATION_ERROR' {
                @($treatmentByAppliesKey['CODE|{0}' -f $codeKey].treatmentId)
            }
            default {
                @()
            }
        }
        Assert-MakerGuardResolutionCondition -Condition (
            Test-MakerGuardResolutionSetEqual `
                -Left @($binding.treatmentIds) `
                -Right @($expectedTreatmentIds)
        )
    }

    Assert-MakerGuardResolutionCondition -Condition (
        Test-MakerGuardResolutionSetEqual `
            -Left @($treatmentById.Keys) `
            -Right @($referencedTreatmentIds)
    )

    $requirementRank = @{ NONE = 0; OPTIONAL = 1; REQUIRED = 2 }
    foreach ($codeKey in $codeEntryByKey.Keys) {
        Assert-MakerGuardResolutionCondition -Condition ($requirementsByCodeKey.ContainsKey($codeKey))
        $effective = 'NONE'
        foreach ($requirement in @($requirementsByCodeKey[$codeKey])) {
            if ($requirementRank[$requirement] -gt $requirementRank[$effective]) {
                $effective = $requirement
            }
        }
        Assert-MakerGuardResolutionCondition -Condition (
            $codeEntryByKey[$codeKey].treatmentRequirement -ceq $effective
        )
    }

    return [pscustomobject][ordered]@{
        codeEntryByKey = $codeEntryByKey
        codeExplanationByKey = $codeExplanationByKey
        actionExplanationById = $actionExplanationById
        treatmentById = $treatmentById
        bindingByContextId = $bindingByContextId
    }
}

function Reset-MakerGuardResolutionContextCache {
    [CmdletBinding()]
    param()

    $script:MakerGuardResolutionContextCache = $null
}

function Get-MakerGuardResolutionContext {
    [CmdletBinding()]
    param()

    if ($null -ne $script:MakerGuardResolutionContextCache) {
        return $script:MakerGuardResolutionContextCache
    }

    try {
        $paths = [ordered]@{
            registry = Join-Path $script:MakerGuardResolutionAssetsDirectory 'diagnostic-registry.v1.json'
            registrySchema = Join-Path $script:MakerGuardResolutionAssetsDirectory 'diagnostic-registry.schema.json'
            catalog = Join-Path $script:MakerGuardResolutionAssetsDirectory 'resolution-catalog.v1.json'
            catalogSchema = Join-Path $script:MakerGuardResolutionAssetsDirectory 'resolution-catalog.schema.json'
            reportSchema = Join-Path $script:MakerGuardResolutionAssetsDirectory 'resolution-guidance-report.schema.json'
        }
        $registryAsset = Get-MakerGuardResolutionJsonAsset -Path $paths.registry -MaxBytes 524288
        $registrySchemaAsset = Get-MakerGuardResolutionJsonAsset -Path $paths.registrySchema -MaxBytes 262144
        $catalogAsset = Get-MakerGuardResolutionJsonAsset -Path $paths.catalog -MaxBytes 1048576
        $catalogSchemaAsset = Get-MakerGuardResolutionJsonAsset -Path $paths.catalogSchema -MaxBytes 262144
        $reportSchemaAsset = Get-MakerGuardResolutionJsonAsset -Path $paths.reportSchema -MaxBytes 262144
        $assetBytes = $registryAsset.bytes + $registrySchemaAsset.bytes +
            $catalogAsset.bytes + $catalogSchemaAsset.bytes + $reportSchemaAsset.bytes
        Assert-MakerGuardResolutionCondition -Condition ($assetBytes -le 2097152)

        $registrySchemaValid = Test-Json -Json $registryAsset.raw `
            -SchemaFile $registrySchemaAsset.path -ErrorAction Stop
        $catalogSchemaValid = Test-Json -Json $catalogAsset.raw `
            -SchemaFile $catalogSchemaAsset.path -ErrorAction Stop
        Assert-MakerGuardResolutionCondition -Condition (
            [bool]$registrySchemaValid -and [bool]$catalogSchemaValid
        )

        $indexes = Assert-MakerGuardResolutionCatalogSemantics `
            -Registry $registryAsset.value `
            -Catalog $catalogAsset.value

        $script:MakerGuardResolutionContextCache = [pscustomobject][ordered]@{
            registry = $registryAsset.value
            catalog = $catalogAsset.value
            reportSchemaPath = $reportSchemaAsset.path
            assetBytes = $assetBytes
            codeEntryByKey = $indexes.codeEntryByKey
            codeExplanationByKey = $indexes.codeExplanationByKey
            actionExplanationById = $indexes.actionExplanationById
            treatmentById = $indexes.treatmentById
            bindingByContextId = $indexes.bindingByContextId
        }
        return $script:MakerGuardResolutionContextCache
    }
    catch {
        $script:MakerGuardResolutionContextCache = $null
        throw 'RESOLUTION_CATALOG_INVALID'
    }
}

function Assert-MakerGuardResolutionGuidanceReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Report,
        [object]$Context
    )

    if ($null -eq $Context) {
        $Context = Get-MakerGuardResolutionContext
    }
    $json = $Report | ConvertTo-Json -Depth 100 -Compress
    $schemaValid = Test-Json -Json $json -SchemaFile $Context.reportSchemaPath -ErrorAction Stop
    Assert-MakerGuardResolutionCondition -Condition ([bool]$schemaValid)
    if ($Report.ok -eq $false) {
        return $Report
    }

    $codeKey = Get-MakerGuardResolutionCodeKey `
        -SourceSurface $Report.query.sourceSurface `
        -Code $Report.query.code
    Assert-MakerGuardResolutionCondition -Condition ($Context.codeExplanationByKey.ContainsKey($codeKey))
    Assert-MakerGuardResolutionCondition -Condition (
        Test-MakerGuardResolutionObjectEqual `
            -Left $Report.codeExplanation `
            -Right $Context.codeExplanationByKey[$codeKey]
    )

    $expectedBindings = @(
        @($Context.catalog.contextBindings) |
            Where-Object {
                $_.emissionContext.sourceSurface -ceq $Report.query.sourceSurface -and
                $_.emissionContext.code -ceq $Report.query.code
            } |
            Sort-Object contextId
    )
    $actualBindings = @($Report.contexts | Sort-Object contextId)
    Assert-MakerGuardResolutionCondition -Condition (
        $expectedBindings.Count -ge 1 -and
        $actualBindings.Count -eq $expectedBindings.Count
    )
    for ($index = 0; $index -lt $expectedBindings.Count; $index++) {
        Assert-MakerGuardResolutionCondition -Condition (
            Test-MakerGuardResolutionObjectEqual `
                -Left $actualBindings[$index] `
                -Right $expectedBindings[$index]
        )
    }
    $expectedSelectionStatus = if ($expectedBindings.Count -eq 1) {
        'SINGLE_CONTEXT'
    }
    else {
        'CONTEXT_REQUIRED'
    }
    Assert-MakerGuardResolutionCondition -Condition (
        $Report.selectionStatus -ceq $expectedSelectionStatus
    )

    $expectedTreatmentIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($binding in $expectedBindings) {
        if ($binding.PSObject.Properties.Name -contains 'treatmentIds') {
            foreach ($treatmentId in @($binding.treatmentIds)) {
                [void]$expectedTreatmentIds.Add([string]$treatmentId)
            }
        }
    }
    Assert-MakerGuardResolutionCondition -Condition (
        Test-MakerGuardResolutionSetEqual `
            -Left @($Report.treatments | ForEach-Object treatmentId) `
            -Right @($expectedTreatmentIds)
    )
    foreach ($treatment in @($Report.treatments)) {
        Assert-MakerGuardResolutionCondition -Condition (
            Test-MakerGuardResolutionObjectEqual `
                -Left $treatment `
                -Right $Context.treatmentById[[string]$treatment.treatmentId]
        )
    }

    $expectedActionIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($treatmentId in $expectedTreatmentIds) {
        $treatment = $Context.treatmentById[$treatmentId]
        if ($treatment.appliesTo.kind -eq 'ACTION') {
            [void]$expectedActionIds.Add([string]$treatment.appliesTo.actionId)
        }
    }
    Assert-MakerGuardResolutionCondition -Condition (
        Test-MakerGuardResolutionSetEqual `
            -Left @($Report.actions | ForEach-Object actionId) `
            -Right @($expectedActionIds)
    )
    foreach ($action in @($Report.actions)) {
        Assert-MakerGuardResolutionCondition -Condition (
            Test-MakerGuardResolutionObjectEqual `
                -Left $action `
                -Right $Context.actionExplanationById[[string]$action.actionId]
        )
    }
    return $Report
}
