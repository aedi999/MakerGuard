Set-StrictMode -Version Latest

$script:MakerGuardMatchAssetsDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'assets'
$script:MakerGuardMatchContextCache = $null

. (Join-Path $PSScriptRoot 'validate-diagnostic-protocol.ps1')
. (Join-Path $PSScriptRoot 'validate-resolution-catalog.ps1')

function Assert-MakerGuardMatchCondition {
    [CmdletBinding()]
    param([Parameter(Mandatory)][bool]$Condition)

    if (-not $Condition) {
        throw 'RESOLUTION_CONTEXT_MATCH_INVALID'
    }
}

function Test-MakerGuardMatchObjectEqual {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Left,
        [Parameter(Mandatory)][object]$Right
    )

    $leftJson = $Left | ConvertTo-Json -Depth 100 -Compress
    $rightJson = $Right | ConvertTo-Json -Depth 100 -Compress
    return $leftJson -ceq $rightJson
}

function Get-MakerGuardMatchSha256Bytes {
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]]$Bytes)

    return [Convert]::ToHexString(
        [System.Security.Cryptography.SHA256]::HashData($Bytes)
    ).ToLowerInvariant()
}

function Get-MakerGuardMatchSelectionId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReportSha256,
        [Parameter(Mandatory)][string]$RegistrySha256,
        [Parameter(Mandatory)][string]$CatalogSha256
    )

    $stream = [System.IO.MemoryStream]::new()
    try {
        foreach ($value in @(
            'V1.9-B1-F0',
            $ReportSha256,
            $RegistrySha256,
            $CatalogSha256
        )) {
            $valueBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$value)
            [byte[]]$lengthBytes = [System.BitConverter]::GetBytes([uint32]$valueBytes.Length)
            if ([System.BitConverter]::IsLittleEndian) {
                [System.Array]::Reverse($lengthBytes)
            }
            $stream.Write($lengthBytes, 0, $lengthBytes.Length)
            $stream.Write($valueBytes, 0, $valueBytes.Length)
        }
        $hash = [System.Security.Cryptography.SHA256]::HashData($stream.ToArray())
        return 'MATCH_{0}' -f [Convert]::ToHexString($hash)
    }
    finally {
        $stream.Dispose()
    }
}

function Test-MakerGuardMatchDuplicateJsonMember {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Json)

    $document = [System.Text.Json.JsonDocument]::Parse($Json)
    try {
        $stack = [System.Collections.Generic.Stack[System.Text.Json.JsonElement]]::new()
        $stack.Push($document.RootElement)
        while ($stack.Count -gt 0) {
            $element = $stack.Pop()
            if ($element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
                $names = [System.Collections.Generic.HashSet[string]]::new(
                    [System.StringComparer]::Ordinal
                )
                foreach ($property in $element.EnumerateObject()) {
                    if (-not $names.Add($property.Name)) {
                        return $true
                    }
                    $stack.Push($property.Value)
                }
            }
            elseif ($element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
                foreach ($item in $element.EnumerateArray()) {
                    $stack.Push($item)
                }
            }
        }
        return $false
    }
    finally {
        $document.Dispose()
    }
}

function Get-MakerGuardMatchJsonAsset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(1, 1048576)][int]$MaxBytes
    )

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    Assert-MakerGuardMatchCondition -Condition (-not $item.PSIsContainer)
    Assert-MakerGuardMatchCondition -Condition (
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0
    )
    Assert-MakerGuardMatchCondition -Condition ($item.Length -le $MaxBytes)

    $bytes = [System.IO.File]::ReadAllBytes($item.FullName)
    Assert-MakerGuardMatchCondition -Condition ($bytes.Length -le $MaxBytes)
    $hasUtf8Bom = $bytes.Length -ge 3 -and
        $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    Assert-MakerGuardMatchCondition -Condition (-not $hasUtf8Bom)

    $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $raw = $strictUtf8.GetString($bytes)
    Assert-MakerGuardMatchCondition -Condition (-not [string]::IsNullOrWhiteSpace($raw))
    Assert-MakerGuardMatchCondition -Condition (
        -not (Test-MakerGuardMatchDuplicateJsonMember -Json $raw)
    )
    $value = $raw | ConvertFrom-Json -Depth 100 -ErrorAction Stop
    return [pscustomobject][ordered]@{
        path = $item.FullName
        byteCount = $bytes.Length
        lastWriteTimeUtcTicks = $item.LastWriteTimeUtc.Ticks
        sha256 = Get-MakerGuardMatchSha256Bytes -Bytes $bytes
        raw = $raw
        value = $value
    }
}

function Get-MakerGuardMatchSourceReportAsset {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.PSIsContainer) {
            throw 'MATCH_SOURCE_PATH_INVALID'
        }
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'MATCH_SOURCE_PATH_UNSAFE'
        }
        if ($item.Length -gt 262144) {
            throw 'MATCH_SOURCE_FILE_TOO_LARGE'
        }
        $bytes = [System.IO.File]::ReadAllBytes($item.FullName)
        if ($bytes.Length -gt 262144) {
            throw 'MATCH_SOURCE_FILE_TOO_LARGE'
        }
        $hasUtf8Bom = $bytes.Length -ge 3 -and
            $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        if ($hasUtf8Bom) {
            throw 'MATCH_SOURCE_ENCODING_INVALID'
        }
        try {
            $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
            $raw = $strictUtf8.GetString($bytes)
        }
        catch {
            throw 'MATCH_SOURCE_ENCODING_INVALID'
        }
        if ([string]::IsNullOrWhiteSpace($raw)) {
            throw 'MATCH_SOURCE_JSON_INVALID'
        }
        try {
            if (Test-MakerGuardMatchDuplicateJsonMember -Json $raw) {
                throw 'MATCH_SOURCE_JSON_INVALID'
            }
            $value = $raw | ConvertFrom-Json -Depth 100 -ErrorAction Stop
        }
        catch {
            throw 'MATCH_SOURCE_JSON_INVALID'
        }
        return [pscustomobject][ordered]@{
            path = $item.FullName
            byteCount = $bytes.Length
            lastWriteTimeUtcTicks = $item.LastWriteTimeUtc.Ticks
            sha256 = Get-MakerGuardMatchSha256Bytes -Bytes $bytes
            raw = $raw
            value = $value
        }
    }
    catch {
        if ($_.Exception.Message -in @(
            'MATCH_SOURCE_PATH_INVALID',
            'MATCH_SOURCE_PATH_UNSAFE',
            'MATCH_SOURCE_FILE_TOO_LARGE',
            'MATCH_SOURCE_ENCODING_INVALID',
            'MATCH_SOURCE_JSON_INVALID'
        )) {
            throw $_.Exception.Message
        }
        throw 'MATCH_SOURCE_PATH_INVALID'
    }
}

function Assert-MakerGuardMatchAssetUnchanged {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Asset)

    $item = Get-Item -LiteralPath $Asset.path -Force -ErrorAction Stop
    Assert-MakerGuardMatchCondition -Condition (-not $item.PSIsContainer)
    Assert-MakerGuardMatchCondition -Condition (
        ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0
    )
    Assert-MakerGuardMatchCondition -Condition ($item.Length -eq $Asset.byteCount)
    Assert-MakerGuardMatchCondition -Condition (
        $item.LastWriteTimeUtc.Ticks -eq $Asset.lastWriteTimeUtcTicks
    )
    $currentBytes = [System.IO.File]::ReadAllBytes($item.FullName)
    Assert-MakerGuardMatchCondition -Condition (
        (Get-MakerGuardMatchSha256Bytes -Bytes $currentBytes) -ceq $Asset.sha256
    )
}

function Reset-MakerGuardResolutionMatchContextCache {
    [CmdletBinding()]
    param()

    $script:MakerGuardMatchContextCache = $null
}

function Get-MakerGuardResolutionMatchContext {
    [CmdletBinding()]
    param([object]$ReportSchemaAsset)

    if ($null -ne $script:MakerGuardMatchContextCache) {
        return $script:MakerGuardMatchContextCache
    }

    try {
        $paths = [ordered]@{
            registry = Join-Path $script:MakerGuardMatchAssetsDirectory 'diagnostic-registry.v1.json'
            registrySchema = Join-Path $script:MakerGuardMatchAssetsDirectory 'diagnostic-registry.schema.json'
            catalog = Join-Path $script:MakerGuardMatchAssetsDirectory 'resolution-catalog.v1.json'
            catalogSchema = Join-Path $script:MakerGuardMatchAssetsDirectory 'resolution-catalog.schema.json'
            invocationSchema = Join-Path $script:MakerGuardMatchAssetsDirectory 'diagnostic-invocation-error.schema.json'
            preflightSchema = Join-Path $script:MakerGuardMatchAssetsDirectory 'preflight-report.schema.json'
            diagnosticSchema = Join-Path $script:MakerGuardMatchAssetsDirectory 'diagnostic-report.schema.json'
            reportSchema = Join-Path $script:MakerGuardMatchAssetsDirectory 'resolution-context-match-report.schema.json'
        }
        $assets = [ordered]@{}
        $assets.registry = Get-MakerGuardMatchJsonAsset -Path $paths.registry -MaxBytes 524288
        $assets.registrySchema = Get-MakerGuardMatchJsonAsset -Path $paths.registrySchema -MaxBytes 262144
        $assets.catalog = Get-MakerGuardMatchJsonAsset -Path $paths.catalog -MaxBytes 1048576
        $assets.catalogSchema = Get-MakerGuardMatchJsonAsset -Path $paths.catalogSchema -MaxBytes 262144
        $assets.invocationSchema = Get-MakerGuardMatchJsonAsset -Path $paths.invocationSchema -MaxBytes 262144
        $assets.preflightSchema = Get-MakerGuardMatchJsonAsset -Path $paths.preflightSchema -MaxBytes 262144
        $assets.diagnosticSchema = Get-MakerGuardMatchJsonAsset -Path $paths.diagnosticSchema -MaxBytes 262144
        if ($null -eq $ReportSchemaAsset) {
            $assets.reportSchema = Get-MakerGuardMatchJsonAsset -Path $paths.reportSchema -MaxBytes 262144
        }
        else {
            Assert-MakerGuardMatchCondition -Condition (
                [System.IO.Path]::GetFullPath($ReportSchemaAsset.path).Equals(
                    [System.IO.Path]::GetFullPath($paths.reportSchema),
                    [System.StringComparison]::OrdinalIgnoreCase
                )
            )
            $assets.reportSchema = $ReportSchemaAsset
        }

        $assetBytes = 0
        foreach ($asset in $assets.Values) {
            $assetBytes += $asset.byteCount
        }
        Assert-MakerGuardMatchCondition -Condition ($assetBytes -le 2621440)

        Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
            -Json $assets.registry.raw -Schema $assets.registrySchema.raw -ErrorAction Stop))
        Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
            -Json $assets.catalog.raw -Schema $assets.catalogSchema.raw -ErrorAction Stop))

        $protocolContext = Get-MakerGuardProtocolContext
        $resolutionContext = Get-MakerGuardResolutionContext
        Assert-MakerGuardMatchCondition -Condition (
            Test-MakerGuardMatchObjectEqual `
                -Left $assets.registry.value `
                -Right $protocolContext.registry
        )
        Assert-MakerGuardMatchCondition -Condition (
            Test-MakerGuardMatchObjectEqual `
                -Left $assets.registry.value `
                -Right $resolutionContext.registry
        )
        Assert-MakerGuardMatchCondition -Condition (
            Test-MakerGuardMatchObjectEqual `
                -Left $assets.catalog.value `
                -Right $resolutionContext.catalog
        )

        $indexes = Assert-MakerGuardResolutionCatalogSemantics `
            -Registry $assets.registry.value `
            -Catalog $assets.catalog.value
        Assert-MakerGuardMatchCondition -Condition (
            $assets.registry.value.registryVersion -ceq 'V1.9-B1-C0a' -and
            $assets.catalog.value.catalogVersion -ceq 'V1.9-B1-C0b'
        )

        $script:MakerGuardMatchContextCache = [pscustomobject][ordered]@{
            registry = $assets.registry.value
            catalog = $assets.catalog.value
            registrySha256 = $assets.registry.sha256
            catalogSha256 = $assets.catalog.sha256
            registrySchemaRaw = $assets.registrySchema.raw
            catalogSchemaRaw = $assets.catalogSchema.raw
            invocationSchemaRaw = $assets.invocationSchema.raw
            preflightSchemaRaw = $assets.preflightSchema.raw
            diagnosticSchemaRaw = $assets.diagnosticSchema.raw
            reportSchemaRaw = $assets.reportSchema.raw
            assetBytes = $assetBytes
            assets = @($assets.Values)
            codeEntryByKey = $indexes.codeEntryByKey
            codeExplanationByKey = $indexes.codeExplanationByKey
            actionExplanationById = $indexes.actionExplanationById
            treatmentById = $indexes.treatmentById
            bindingByContextId = $indexes.bindingByContextId
        }
        return $script:MakerGuardMatchContextCache
    }
    catch {
        $script:MakerGuardMatchContextCache = $null
        throw 'RESOLUTION_CONTEXT_MATCH_ASSET_INVALID'
    }
}

function Test-MakerGuardMatchSourceCandidate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet(
            'PREFLIGHT_REPORT', 'DIAGNOSTIC_REPORT',
            'PREFLIGHT_INVOCATION_ERROR', 'DIAGNOSTIC_INVOCATION_ERROR'
        )][string]$Kind,
        [Parameter(Mandatory)][object]$InputObject,
        [Parameter(Mandatory)][object]$Context
    )

    try {
        $protocolContext = [pscustomobject]@{ registry = $Context.registry }
        switch ($Kind) {
            'PREFLIGHT_REPORT' {
                Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
                    -Json ($InputObject | ConvertTo-Json -Depth 100 -Compress) `
                    -Schema $Context.preflightSchemaRaw -ErrorAction Stop))
                Assert-MakerGuardPreflightProtocolReport `
                    -Report $InputObject -ProtocolContext $protocolContext
            }
            'DIAGNOSTIC_REPORT' {
                Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
                    -Json ($InputObject | ConvertTo-Json -Depth 100 -Compress) `
                    -Schema $Context.diagnosticSchemaRaw -ErrorAction Stop))
                Assert-MakerGuardDiagnosticProtocolReport `
                    -Report $InputObject -ProtocolContext $protocolContext
            }
            'PREFLIGHT_INVOCATION_ERROR' {
                Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
                    -Json ($InputObject | ConvertTo-Json -Depth 100 -Compress) `
                    -Schema $Context.invocationSchemaRaw -ErrorAction Stop))
                Assert-MakerGuardMatchCondition -Condition (
                    $InputObject.ok -eq $false -and
                    $InputObject.preflightVersion -ceq 'V1.8-B1-R0'
                )
                $matches = @($Context.registry.emissionContexts | Where-Object {
                    $_.kind -ceq 'INVOCATION_ERROR' -and
                    $_.sourceSurface -ceq 'PREFLIGHT_INVOCATION_ERROR' -and
                    $_.code -ceq $InputObject.errorCode
                })
                Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
            }
            'DIAGNOSTIC_INVOCATION_ERROR' {
                Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
                    -Json ($InputObject | ConvertTo-Json -Depth 100 -Compress) `
                    -Schema $Context.invocationSchemaRaw -ErrorAction Stop))
                Assert-MakerGuardMatchCondition -Condition (
                    $InputObject.ok -eq $false -and
                    $InputObject.diagnosticVersion -ceq 'V1.7-B1-D3'
                )
                $matches = @($Context.registry.emissionContexts | Where-Object {
                    $_.kind -ceq 'INVOCATION_ERROR' -and
                    $_.sourceSurface -ceq 'DIAGNOSTIC_INVOCATION_ERROR' -and
                    $_.code -ceq $InputObject.errorCode
                })
                Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
            }
        }
        return $true
    }
    catch {
        return $false
    }
}

function Get-MakerGuardMatchSourceKind {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$InputObject,
        [Parameter(Mandatory)][object]$Context
    )

    $matches = [System.Collections.Generic.List[string]]::new()
    foreach ($kind in @(
        'PREFLIGHT_REPORT',
        'DIAGNOSTIC_REPORT',
        'PREFLIGHT_INVOCATION_ERROR',
        'DIAGNOSTIC_INVOCATION_ERROR'
    )) {
        if (Test-MakerGuardMatchSourceCandidate `
            -Kind $kind -InputObject $InputObject -Context $Context) {
            [void]$matches.Add($kind)
        }
    }
    Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
    return $matches[0]
}

function Get-MakerGuardResolutionMatchExpectedData {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$SourceObject,
        [Parameter(Mandatory)][ValidateSet(
            'PREFLIGHT_REPORT', 'DIAGNOSTIC_REPORT',
            'PREFLIGHT_INVOCATION_ERROR', 'DIAGNOSTIC_INVOCATION_ERROR'
        )][string]$SourceKind,
        [Parameter(Mandatory)][object]$SourceAsset,
        [Parameter(Mandatory)][object]$Context
    )

    $occurrences = [System.Collections.Generic.List[object]]::new()
    $bindingById = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    $codeKeys = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )

    $addContext = {
        param(
            [Parameter(Mandatory)][string]$OccurrenceKind,
            [Parameter(Mandatory)][int]$Sequence,
            [Parameter(Mandatory)][object]$EmissionContext
        )

        $contextId = Get-MakerGuardResolutionContextId -EmissionContext $EmissionContext
        Assert-MakerGuardMatchCondition -Condition (
            $Context.bindingByContextId.ContainsKey($contextId)
        )
        $binding = $Context.bindingByContextId[$contextId]
        Assert-MakerGuardMatchCondition -Condition (
            Test-MakerGuardMatchObjectEqual `
                -Left $binding.emissionContext `
                -Right $EmissionContext
        )
        if (-not $bindingById.ContainsKey($contextId)) {
            $bindingById[$contextId] = $binding
        }
        $codeKey = Get-MakerGuardResolutionCodeKey `
            -SourceSurface ([string]$EmissionContext.sourceSurface) `
            -Code ([string]$EmissionContext.code)
        Assert-MakerGuardMatchCondition -Condition (
            $Context.codeExplanationByKey.ContainsKey($codeKey)
        )
        [void]$codeKeys.Add($codeKey)
        [void]$occurrences.Add([pscustomobject][ordered]@{
            sourceKind = $OccurrenceKind
            sourceSequence = $Sequence
            sourceSurface = [string]$EmissionContext.sourceSurface
            code = [string]$EmissionContext.code
            contextId = $contextId
        })
    }

    $registryContexts = @($Context.registry.emissionContexts)
    switch ($SourceKind) {
        'PREFLIGHT_REPORT' {
            for ($index = 0; $index -lt @($SourceObject.checks).Count; $index++) {
                $check = $SourceObject.checks[$index]
                $matches = @($registryContexts | Where-Object {
                    $_.kind -ceq 'PREFLIGHT_CHECK' -and
                    $_.sourceSurface -ceq 'PREFLIGHT_REASON' -and
                    $_.code -ceq $check.reasonCode -and
                    $_.checkId -ceq $check.id -and
                    $_.category -ceq $check.category -and
                    $_.reportStatus -ceq $check.status
                })
                Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
                & $addContext -OccurrenceKind 'PREFLIGHT_CHECK' `
                    -Sequence ($index + 1) -EmissionContext $matches[0]
            }
            foreach ($action in @($SourceObject.preparationPlan)) {
                $matches = @($registryContexts | Where-Object {
                    $_.kind -ceq 'PREFLIGHT_ACTION' -and
                    $_.sourceSurface -ceq 'PREFLIGHT_REASON' -and
                    $_.code -ceq $action.reasonCode -and
                    $_.actionId -ceq $action.actionId -and
                    $_.category -ceq $action.category -and
                    $_.requirement -ceq $action.requirement -and
                    $_.artifact -ceq $action.artifact
                })
                Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
                & $addContext -OccurrenceKind 'PREFLIGHT_ACTION' `
                    -Sequence ([int]$action.sequence) -EmissionContext $matches[0]
            }
        }
        'DIAGNOSTIC_REPORT' {
            Assert-MakerGuardMatchCondition -Condition (@($SourceObject.findings).Count -le 512)
            for ($index = 0; $index -lt @($SourceObject.findings).Count; $index++) {
                $finding = $SourceObject.findings[$index]
                $matches = @($registryContexts | Where-Object {
                    $_.kind -ceq 'DIAGNOSTIC' -and
                    $_.sourceSurface -ceq 'DIAGNOSTIC_CODE' -and
                    $_.code -ceq $finding.code -and
                    $_.category -ceq $finding.category -and
                    $_.severity -ceq $finding.severity
                })
                Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
                & $addContext -OccurrenceKind 'DIAGNOSTIC' `
                    -Sequence ($index + 1) -EmissionContext $matches[0]
            }
        }
        'PREFLIGHT_INVOCATION_ERROR' {
            $matches = @($registryContexts | Where-Object {
                $_.kind -ceq 'INVOCATION_ERROR' -and
                $_.sourceSurface -ceq 'PREFLIGHT_INVOCATION_ERROR' -and
                $_.code -ceq $SourceObject.errorCode
            })
            Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
            & $addContext -OccurrenceKind 'INVOCATION_ERROR' `
                -Sequence 1 -EmissionContext $matches[0]
        }
        'DIAGNOSTIC_INVOCATION_ERROR' {
            $matches = @($registryContexts | Where-Object {
                $_.kind -ceq 'INVOCATION_ERROR' -and
                $_.sourceSurface -ceq 'DIAGNOSTIC_INVOCATION_ERROR' -and
                $_.code -ceq $SourceObject.errorCode
            })
            Assert-MakerGuardMatchCondition -Condition ($matches.Count -eq 1)
            & $addContext -OccurrenceKind 'INVOCATION_ERROR' `
                -Sequence 1 -EmissionContext $matches[0]
        }
    }
    Assert-MakerGuardMatchCondition -Condition (
        $occurrences.Count -le 512
    )

    $matchedContexts = @(
        $bindingById.Values | Sort-Object contextId -CaseSensitive
    )
    $codeDefinitions = @(
        $codeKeys |
            ForEach-Object { $Context.codeExplanationByKey[[string]$_] } |
            Sort-Object sourceSurface, code -CaseSensitive
    )

    $treatmentIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    $requiredModes = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    $requirementRank = @{ NONE = 0; OPTIONAL = 1; REQUIRED = 2 }
    $overallRequirement = 'NONE'
    foreach ($binding in $matchedContexts) {
        if ($requirementRank[[string]$binding.effectiveRequirement] -gt
            $requirementRank[$overallRequirement]) {
            $overallRequirement = [string]$binding.effectiveRequirement
        }
        $bindingTreatmentIds = if (
            $binding.PSObject.Properties.Name -contains 'treatmentIds'
        ) {
            @($binding.treatmentIds)
        }
        else {
            @()
        }
        foreach ($treatmentId in $bindingTreatmentIds) {
            Assert-MakerGuardMatchCondition -Condition (
                $Context.treatmentById.ContainsKey([string]$treatmentId)
            )
            [void]$treatmentIds.Add([string]$treatmentId)
            if ($binding.effectiveRequirement -ceq 'REQUIRED') {
                [void]$requiredModes.Add(
                    [string]$Context.treatmentById[[string]$treatmentId].handlingMode
                )
            }
        }
    }
    $treatmentDefinitions = @(
        $treatmentIds |
            ForEach-Object { $Context.treatmentById[[string]$_] } |
            Sort-Object treatmentId -CaseSensitive
    )

    $actionIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($treatment in $treatmentDefinitions) {
        if ($treatment.appliesTo.kind -ceq 'ACTION') {
            [void]$actionIds.Add([string]$treatment.appliesTo.actionId)
        }
    }
    $actionDefinitions = @(
        $actionIds |
            ForEach-Object {
                Assert-MakerGuardMatchCondition -Condition (
                    $Context.actionExplanationById.ContainsKey([string]$_)
                )
                $Context.actionExplanationById[[string]$_]
            } |
            Sort-Object actionId -CaseSensitive
    )

    $sourceInfo = [ordered]@{
        kind = $SourceKind
        schemaVersion = [string]$SourceObject.schemaVersion
        protocolVersion = if ($SourceKind -like 'PREFLIGHT*') {
            [string]$SourceObject.preflightVersion
        }
        else {
            [string]$SourceObject.diagnosticVersion
        }
        reportSha256 = $SourceAsset.sha256
        registrySha256 = $Context.registrySha256
        catalogSha256 = $Context.catalogSha256
    }
    if ($SourceKind -in @('PREFLIGHT_REPORT', 'DIAGNOSTIC_REPORT')) {
        $sourceInfo.generatedAt = if ($SourceObject.generatedAt -is [datetime]) {
            $SourceObject.generatedAt.ToUniversalTime().ToString(
                'o',
                [System.Globalization.CultureInfo]::InvariantCulture
            )
        }
        else {
            [string]$SourceObject.generatedAt
        }
        $sourceInfo.projectFingerprint = [string]$SourceObject.project.pathFingerprint
    }
    $sourceDisposition = switch ($SourceKind) {
        'PREFLIGHT_REPORT' { [string]$SourceObject.overallDisposition }
        'DIAGNOSTIC_REPORT' { [string]$SourceObject.summary.overallDisposition }
        default { 'ERROR' }
    }

    $summary = [pscustomobject][ordered]@{
        sourceOccurrenceCount = $occurrences.Count
        uniqueContextCount = $matchedContexts.Count
        codeDefinitionCount = $codeDefinitions.Count
        actionDefinitionCount = $actionDefinitions.Count
        treatmentDefinitionCount = $treatmentDefinitions.Count
        noneContextCount = @($matchedContexts | Where-Object effectiveRequirement -ceq 'NONE').Count
        optionalContextCount = @($matchedContexts | Where-Object effectiveRequirement -ceq 'OPTIONAL').Count
        requiredContextCount = @($matchedContexts | Where-Object effectiveRequirement -ceq 'REQUIRED').Count
    }
    return [pscustomobject][ordered]@{
        selectionId = Get-MakerGuardMatchSelectionId `
            -ReportSha256 $SourceAsset.sha256 `
            -RegistrySha256 $Context.registrySha256 `
            -CatalogSha256 $Context.catalogSha256
        source = [pscustomobject]$sourceInfo
        sourceDisposition = $sourceDisposition
        overallRequirement = $overallRequirement
        requiredHandlingModes = @($requiredModes | Sort-Object -CaseSensitive)
        sourceOccurrences = @($occurrences)
        matchedContexts = $matchedContexts
        codeDefinitions = $codeDefinitions
        actionDefinitions = $actionDefinitions
        treatmentDefinitions = $treatmentDefinitions
        summary = $summary
    }
}

function Assert-MakerGuardResolutionContextMatchReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Report,
        [Parameter(Mandatory)][object]$SourceAsset,
        [Parameter(Mandatory)][object]$Context
    )

    $json = $Report | ConvertTo-Json -Depth 100 -Compress
    $reportBytes = [System.Text.Encoding]::UTF8.GetByteCount($json)
    Assert-MakerGuardMatchCondition -Condition ($reportBytes -le 524288)
    Assert-MakerGuardMatchCondition -Condition (
        ($Context.assetBytes + $SourceAsset.byteCount + $reportBytes) -le 3145728
    )
    Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
        -Json $json -Schema $Context.reportSchemaRaw -ErrorAction Stop))
    Assert-MakerGuardMatchCondition -Condition ($Report.ok -eq $true)

    $sourceKind = Get-MakerGuardMatchSourceKind `
        -InputObject $SourceAsset.value -Context $Context
    $expected = Get-MakerGuardResolutionMatchExpectedData `
        -SourceObject $SourceAsset.value `
        -SourceKind $sourceKind `
        -SourceAsset $SourceAsset `
        -Context $Context
    foreach ($propertyName in @(
        'selectionId', 'source', 'sourceDisposition', 'overallRequirement',
        'requiredHandlingModes', 'sourceOccurrences', 'matchedContexts',
        'codeDefinitions', 'actionDefinitions', 'treatmentDefinitions', 'summary'
    )) {
        Assert-MakerGuardMatchCondition -Condition (
            Test-MakerGuardMatchObjectEqual `
                -Left $Report.$propertyName `
                -Right $expected.$propertyName
        )
    }
    return $Report
}

function New-MakerGuardResolutionContextMatchReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$SourceAsset,
        [Parameter(Mandatory)][object]$Context
    )

    $sourceKind = Get-MakerGuardMatchSourceKind `
        -InputObject $SourceAsset.value -Context $Context
    $expected = Get-MakerGuardResolutionMatchExpectedData `
        -SourceObject $SourceAsset.value `
        -SourceKind $sourceKind `
        -SourceAsset $SourceAsset `
        -Context $Context
    $report = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        selectorVersion = 'V1.9-B1-F0'
        executionAvailability = 'NOT_IMPLEMENTED'
        authorizationStatus = 'NOT_GRANTED'
        freshnessStatus = 'NOT_VERIFIED'
        executionOrder = 'NOT_DEFINED'
        ok = $true
        matchStatus = 'REPORT_CONTEXTS_MATCHED'
        selectionId = $expected.selectionId
        source = $expected.source
        sourceDisposition = $expected.sourceDisposition
        overallRequirement = $expected.overallRequirement
        requiredHandlingModes = $expected.requiredHandlingModes
        notices = @(
            'SOURCE_REPORT_ONLY',
            'PROJECT_NOT_READ',
            'SOURCE_AUTHENTICITY_NOT_PROVEN',
            'SOURCE_REPORT_FRESHNESS_NOT_VERIFIED',
            'REVERIFY_BEFORE_EXECUTION',
            'NO_TREATMENT_RANKING',
            'NO_EXECUTION'
        )
        sourceOccurrences = $expected.sourceOccurrences
        matchedContexts = $expected.matchedContexts
        codeDefinitions = $expected.codeDefinitions
        actionDefinitions = $expected.actionDefinitions
        treatmentDefinitions = $expected.treatmentDefinitions
        summary = $expected.summary
    }
    return Assert-MakerGuardResolutionContextMatchReport `
        -Report $report -SourceAsset $SourceAsset -Context $Context
}

function New-MakerGuardResolutionContextMatchErrorReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet(
            'MATCH_ASSET_INVALID', 'MATCH_CONTEXT_INVALID',
            'MATCH_FORMAT_UNSUPPORTED', 'MATCH_INTERNAL_ERROR',
            'MATCH_OUTPUT_TOO_LARGE', 'MATCH_PARAMETER_UNSUPPORTED',
            'MATCH_SOURCE_ENCODING_INVALID',
            'MATCH_SOURCE_FILE_TOO_LARGE', 'MATCH_SOURCE_JSON_INVALID',
            'MATCH_SOURCE_PATH_INVALID', 'MATCH_SOURCE_PATH_UNSAFE',
            'MATCH_SOURCE_PROTOCOL_INVALID'
        )][string]$ErrorCode,
        [Parameter(Mandatory)][string]$ReportSchemaRaw
    )

    $report = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        selectorVersion = 'V1.9-B1-F0'
        executionAvailability = 'NOT_IMPLEMENTED'
        authorizationStatus = 'NOT_GRANTED'
        ok = $false
        errorCode = $ErrorCode
        notices = @('NO_PARTIAL_REPORT', 'NO_EXECUTION')
    }
    $json = $report | ConvertTo-Json -Depth 20 -Compress
    Assert-MakerGuardMatchCondition -Condition ([bool](Test-Json `
        -Json $json -Schema $ReportSchemaRaw -ErrorAction Stop))
    return $report
}
