Set-StrictMode -Version Latest

function Add-MakerGuardReadinessCheck {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Checks,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][ValidateSet(
            'INPUT', 'HOST', 'CONFIG', 'DEPENDENCY', 'SHELL'
        )][string]$Category,
        [Parameter(Mandatory)][ValidateSet(
            'PASS', 'ACTION_REQUIRED', 'DECISION_REQUIRED', 'BLOCKED',
            'NOT_APPLICABLE', 'GUIDANCE'
        )][string]$Status,
        [Parameter(Mandatory)][string]$ReasonCode
    )

    [void]$Checks.Add([pscustomobject][ordered]@{
        id = $Id
        category = $Category
        status = $Status
        reasonCode = $ReasonCode
    })
}

function Add-MakerGuardPreparationAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Actions,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$SeenActionIds,
        [Parameter(Mandatory)][string]$ActionId,
        [Parameter(Mandatory)][ValidateSet(
            'INPUT', 'HOST', 'CONFIG', 'DEPENDENCY', 'SHELL'
        )][string]$Category,
        [Parameter(Mandatory)][ValidateSet('REQUIRED', 'GUIDANCE')][string]$Requirement,
        [Parameter(Mandatory)][string]$ReasonCode,
        [Parameter(Mandatory)][ValidateSet(
            'NONE', 'HOST_WINDOWS', 'HOST_POWERSHELL', 'HOST_GIT', 'HOST_NODE',
            'HOST_NPM', '.editorconfig', '.gitattributes', 'package.json',
            'package-lock.json', 'node_modules', 'NODE_DEPENDENCIES',
            'POWERSHELL_SCRIPTS'
        )][string]$Artifact,
        [Parameter(Mandatory)][ValidateRange(1, 1000)][int]$SortOrder
    )

    if (-not $SeenActionIds.Add($ActionId)) {
        return
    }

    [void]$Actions.Add([pscustomobject][ordered]@{
        sortOrder = $SortOrder
        actionId = $ActionId
        category = $Category
        requirement = $Requirement
        reasonCode = $ReasonCode
        artifact = $Artifact
    })
}

function Get-MakerGuardReadinessTextFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateRange(1, 1048576)][int]$MaxBytes = 65536
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject][ordered]@{
            status = 'MISSING'
            text = $null
        }
    }

    $stream = $null
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            return [pscustomobject][ordered]@{
                status = 'REPARSE'
                text = $null
            }
        }
        if ($item.PSIsContainer) {
            return [pscustomobject][ordered]@{
                status = 'NOT_FILE'
                text = $null
            }
        }
        if ($item.Length -gt $MaxBytes) {
            return [pscustomobject][ordered]@{
                status = 'OVERSIZED'
                text = $null
            }
        }

        $stream = [System.IO.File]::Open(
            $item.FullName,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::Read
        )
        if ($stream.Length -gt $MaxBytes) {
            return [pscustomobject][ordered]@{
                status = 'OVERSIZED'
                text = $null
            }
        }

        $buffer = [byte[]]::new([int]$stream.Length)
        $offset = 0
        while ($offset -lt $buffer.Length) {
            $read = $stream.Read($buffer, $offset, $buffer.Length - $offset)
            if ($read -eq 0) {
                break
            }
            $offset += $read
        }
        if ($offset -ne $buffer.Length -or $stream.ReadByte() -ne -1) {
            return [pscustomobject][ordered]@{
                status = 'UNREADABLE'
                text = $null
            }
        }

        $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
        try {
            $text = $strictUtf8.GetString($buffer)
        }
        catch [System.Text.DecoderFallbackException] {
            return [pscustomobject][ordered]@{
                status = 'INVALID_UTF8'
                text = $null
            }
        }
        if ($text -match '[\u0000-\u0008\u000B\u000C\u000E-\u001F]') {
            return [pscustomobject][ordered]@{
                status = 'INVALID_TEXT'
                text = $null
            }
        }

        return [pscustomobject][ordered]@{
            status = 'VALID'
            text = $text.TrimStart([char]0xFEFF)
        }
    }
    catch {
        return [pscustomobject][ordered]@{
            status = 'UNREADABLE'
            text = $null
        }
    }
    finally {
        if ($null -ne $stream) {
            $stream.Dispose()
        }
    }
}

function Get-MakerGuardEditorConfigObservation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('Unspecified', 'LF', 'CRLF')][string]$LineEndingPolicy
    )

    $probe = Get-MakerGuardReadinessTextFile -Path (Join-Path $ProjectRoot '.editorconfig')
    $observation = [ordered]@{
        fileStatus = $probe.status
        root = 'NOT_CHECKED'
        charset = 'NOT_CHECKED'
        lineEnding = 'NOT_CHECKED'
        finalNewline = 'NOT_CHECKED'
    }
    if ($probe.status -ne 'VALID') {
        return [pscustomobject]$observation
    }

    $rootValue = $null
    $globalProperties = [ordered]@{}
    $currentSection = '<ROOT>'
    foreach ($line in ([string]$probe.text -split '\r\n|\n|\r')) {
        $trimmed = $line.Trim()
        if (
            $trimmed.Length -eq 0 -or
            $trimmed.StartsWith('#', [System.StringComparison]::Ordinal) -or
            $trimmed.StartsWith(';', [System.StringComparison]::Ordinal)
        ) {
            continue
        }

        $sectionMatch = [regex]::Match($trimmed, '^\[([^\]]+)\]$')
        if ($sectionMatch.Success) {
            $currentSection = $sectionMatch.Groups[1].Value.Trim().ToLowerInvariant()
            continue
        }

        $propertyMatch = [regex]::Match($trimmed, '^([^=:#]+)\s*[=:]\s*(.*?)\s*$')
        if (-not $propertyMatch.Success) {
            continue
        }
        $name = $propertyMatch.Groups[1].Value.Trim().ToLowerInvariant()
        $value = $propertyMatch.Groups[2].Value.Trim().ToLowerInvariant()
        if ($currentSection -eq '<ROOT>' -and $name -eq 'root') {
            $rootValue = $value
            continue
        }
        if ($currentSection -in @('*', '**', '**/*')) {
            $globalProperties[$name] = $value
        }
    }

    $observation.root = if ($rootValue -eq 'true') {
        'MATCH'
    }
    elseif ($null -eq $rootValue) {
        'MISSING'
    }
    else {
        'MISMATCH'
    }
    $observation.charset = if (-not $globalProperties.Contains('charset')) {
        'MISSING'
    }
    elseif ($globalProperties.charset -eq 'utf-8') {
        'MATCH'
    }
    else {
        'MISMATCH'
    }
    $observation.finalNewline = if (-not $globalProperties.Contains('insert_final_newline')) {
        'MISSING'
    }
    elseif ($globalProperties.insert_final_newline -eq 'true') {
        'MATCH'
    }
    else {
        'MISMATCH'
    }
    if ($LineEndingPolicy -eq 'Unspecified') {
        $observation.lineEnding = 'NOT_CHECKED'
    }
    elseif (-not $globalProperties.Contains('end_of_line')) {
        $observation.lineEnding = 'MISSING'
    }
    elseif ($globalProperties.end_of_line -eq $LineEndingPolicy.ToLowerInvariant()) {
        $observation.lineEnding = 'MATCH'
    }
    else {
        $observation.lineEnding = 'MISMATCH'
    }

    return [pscustomobject]$observation
}

function Get-MakerGuardGitAttributesObservation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet('Unspecified', 'LF', 'CRLF')][string]$LineEndingPolicy
    )

    $probe = Get-MakerGuardReadinessTextFile -Path (Join-Path $ProjectRoot '.gitattributes')
    $observation = [ordered]@{
        fileStatus = $probe.status
        expectedEol = if ($LineEndingPolicy -eq 'Unspecified') {
            'UNSPECIFIED'
        }
        else {
            $LineEndingPolicy
        }
        canonicalRule = 'NOT_CHECKED'
    }
    if ($probe.status -ne 'VALID' -or $LineEndingPolicy -eq 'Unspecified') {
        return [pscustomobject]$observation
    }

    $starRules = [System.Collections.Generic.List[object]]::new()
    foreach ($line in ([string]$probe.text -split '\r\n|\n|\r')) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#', [System.StringComparison]::Ordinal)) {
            continue
        }
        $tokens = @($trimmed -split '\s+' | Where-Object { $_.Length -gt 0 })
        if ($tokens.Count -ge 1 -and $tokens[0] -eq '*') {
            [void]$starRules.Add($tokens)
        }
    }

    if ($starRules.Count -eq 0) {
        $observation.canonicalRule = 'MISSING'
        return [pscustomobject]$observation
    }
    if ($starRules.Count -ne 1) {
        $observation.canonicalRule = 'MISMATCH'
        return [pscustomobject]$observation
    }

    $rule = @($starRules[0])
    $expectedEolToken = 'eol={0}' -f $LineEndingPolicy.ToLowerInvariant()
    $observation.canonicalRule = if (
        $rule.Count -eq 3 -and
        $rule -contains 'text=auto' -and
        $rule -contains $expectedEolToken
    ) {
        'MATCH'
    }
    else {
        'MISMATCH'
    }
    return [pscustomobject]$observation
}

function Get-MakerGuardReadinessHostProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][bool]$IncludeNodeNpm
    )

    $hostIsWindows = [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform(
        [System.Runtime.InteropServices.OSPlatform]::Windows
    )
    $isSupportedPowerShell = (
        $hostIsWindows -and
        $PSVersionTable.PSEdition -eq 'Core' -and
        $PSVersionTable.PSVersion.Major -ge 7
    )
    $definitions = [System.Collections.Generic.List[object]]::new()
    [void]$definitions.Add([pscustomobject]@{
        Name = 'git'
        Commands = @('git.exe')
        Arguments = @('--version')
        VersionSource = 'PROCESS'
    })
    if ($IncludeNodeNpm) {
        [void]$definitions.Add([pscustomobject]@{
            Name = 'node'
            Commands = @('node.exe')
            Arguments = @('--version')
            VersionSource = 'PROCESS'
        })
        [void]$definitions.Add([pscustomobject]@{
            Name = 'npm'
            Commands = @('npm.cmd')
            Arguments = @()
            VersionSource = 'NPM_MANIFEST'
        })
    }

    $tools = [System.Collections.Generic.List[object]]::new()
    foreach ($definition in $definitions) {
        $candidates = @(Get-MakerGuardCommandCandidates -CommandNames $definition.Commands)
        if ($candidates.Count -eq 0) {
            [void]$tools.Add([pscustomobject][ordered]@{
                name = $definition.Name
                status = 'MISSING'
                candidateCount = 0
                versionStatus = 'SKIP'
                version = $null
            })
            continue
        }

        $selectedPath = $candidates[0]
        $insideProject = Test-MakerGuardPathWithin -Root $ProjectRoot -Candidate $selectedPath
        $versionResult = [pscustomobject][ordered]@{
            status = 'SKIP'
            version = $null
        }
        if (-not $insideProject) {
            if ($definition.VersionSource -eq 'NPM_MANIFEST') {
                $npmVersion = Get-MakerGuardNpmVersion -NpmCommandPath $selectedPath
                $versionResult = [pscustomobject][ordered]@{
                    status = if ($null -eq $npmVersion) { 'SKIP' } else { 'PASS' }
                    version = $npmVersion
                }
            }
            else {
                $versionProbeParameters = @{
                    Executable = $selectedPath
                    Arguments = $definition.Arguments
                }
                $processResult = Invoke-MakerGuardVersionProbe @versionProbeParameters
                $versionResult = [pscustomobject][ordered]@{
                    status = $processResult.status
                    version = $processResult.version
                }
            }
        }

        if ($versionResult.status -eq 'PASS' -and $null -ne $versionResult.version) {
            $safeVersionParameters = @{
                ToolName = $definition.Name
                Output = [string]$versionResult.version
            }
            $safeVersion = Get-MakerGuardSafeVersionToken @safeVersionParameters
            if ($null -eq $safeVersion) {
                $versionResult.status = 'SKIP'
                $versionResult.version = $null
            }
            else {
                $versionResult.version = $safeVersion
            }
        }

        [void]$tools.Add([pscustomobject][ordered]@{
            name = $definition.Name
            status = if ($insideProject) { 'PROJECT_SHADOWED' } else { 'FOUND' }
            candidateCount = $candidates.Count
            versionStatus = $versionResult.status
            version = $versionResult.version
        })
    }

    return [pscustomobject][ordered]@{
        platform = if ($hostIsWindows) { 'WINDOWS' } else { 'OTHER' }
        powershell = [pscustomobject][ordered]@{
            edition = [string]$PSVersionTable.PSEdition
            version = $PSVersionTable.PSVersion.ToString()
            supported = $isSupportedPowerShell
        }
        tools = @($tools)
    }
}

function Get-MakerGuardReadinessToolRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Environment,
        [Parameter(Mandatory)][string]$Name
    )

    return @($Environment.tools | Where-Object { $_.name -eq $Name }) | Select-Object -First 1
}

function Get-MakerGuardProjectReadiness {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidateSet(
            'Unspecified', 'Generic', 'NodeNpm', 'PowerShell', 'NodeNpmPowerShell'
        )][string]$ProjectType,
        [Parameter(Mandatory)][ValidateSet(
            'Unspecified', 'Windows', 'CrossPlatform'
        )][string]$TargetPlatform,
        [Parameter(Mandatory)][ValidateSet(
            'Unspecified', 'LF', 'CRLF'
        )][string]$LineEndingPolicy,
        [AllowNull()][object]$HostEnvironment,
        [DateTimeOffset]$GeneratedAt = [DateTimeOffset]::UtcNow
    )

    $normalizedProjectPath = Get-MakerGuardNormalizedDirectoryPath -Path $ProjectRoot
    $nodeProfile = $ProjectType -in @('NodeNpm', 'NodeNpmPowerShell')
    $powerShellProfile = $ProjectType -in @('PowerShell', 'NodeNpmPowerShell')
    if ($null -eq $HostEnvironment) {
        $hostProbeParameters = @{
            ProjectRoot = $normalizedProjectPath
            IncludeNodeNpm = $nodeProfile
        }
        $HostEnvironment = Get-MakerGuardReadinessHostProbe @hostProbeParameters
    }

    $checks = [System.Collections.Generic.List[object]]::new()
    $actions = [System.Collections.Generic.List[object]]::new()
    $seenActionIds = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )

    foreach ($inputDefinition in @(
        [pscustomobject]@{
            Id = 'INPUT.PROJECT_TYPE'
            Value = $ProjectType
            MissingReason = 'PROJECT_TYPE_UNSPECIFIED'
            ReadyReason = 'PROJECT_TYPE_SPECIFIED'
            Action = 'DECIDE_PROJECT_TYPE'
            Sort = 10
        }
        [pscustomobject]@{
            Id = 'INPUT.TARGET_PLATFORM'
            Value = $TargetPlatform
            MissingReason = 'TARGET_PLATFORM_UNSPECIFIED'
            ReadyReason = 'TARGET_PLATFORM_SPECIFIED'
            Action = 'DECIDE_TARGET_PLATFORM'
            Sort = 20
        }
        [pscustomobject]@{
            Id = 'INPUT.LINE_ENDING_POLICY'
            Value = $LineEndingPolicy
            MissingReason = 'LINE_ENDING_POLICY_UNSPECIFIED'
            ReadyReason = 'LINE_ENDING_POLICY_SPECIFIED'
            Action = 'DECIDE_LINE_ENDING_POLICY'
            Sort = 30
        }
    )) {
        if ($inputDefinition.Value -eq 'Unspecified') {
            Add-MakerGuardReadinessCheck $checks $inputDefinition.Id 'INPUT' 'DECISION_REQUIRED' $inputDefinition.MissingReason
            Add-MakerGuardPreparationAction $actions $seenActionIds $inputDefinition.Action 'INPUT' 'REQUIRED' $inputDefinition.MissingReason 'NONE' $inputDefinition.Sort
        }
        else {
            Add-MakerGuardReadinessCheck $checks $inputDefinition.Id 'INPUT' 'PASS' $inputDefinition.ReadyReason
        }
    }

    if ($HostEnvironment.platform -eq 'WINDOWS') {
        Add-MakerGuardReadinessCheck $checks 'HOST.WINDOWS' 'HOST' 'PASS' 'WINDOWS_HOST_READY'
    }
    else {
        Add-MakerGuardReadinessCheck $checks 'HOST.WINDOWS' 'HOST' 'BLOCKED' 'WINDOWS_HOST_REQUIRED'
        Add-MakerGuardPreparationAction $actions $seenActionIds 'USE_WINDOWS_HOST' 'HOST' 'REQUIRED' 'WINDOWS_HOST_REQUIRED' 'HOST_WINDOWS' 40
    }

    if ([bool]$HostEnvironment.powershell.supported) {
        Add-MakerGuardReadinessCheck $checks 'HOST.POWERSHELL' 'HOST' 'PASS' 'POWERSHELL_7_READY'
    }
    else {
        Add-MakerGuardReadinessCheck $checks 'HOST.POWERSHELL' 'HOST' 'BLOCKED' 'POWERSHELL_7_REQUIRED'
        Add-MakerGuardPreparationAction $actions $seenActionIds 'USE_POWERSHELL_7' 'HOST' 'REQUIRED' 'POWERSHELL_7_REQUIRED' 'HOST_POWERSHELL' 50
    }

    $requiredToolNames = @('git')
    if ($nodeProfile) {
        $requiredToolNames += @('node', 'npm')
    }
    $toolSettings = @{
        git = [pscustomobject]@{
            Check = 'HOST.GIT'
            Missing = 'GIT_MISSING'
            Shadowed = 'GIT_PROJECT_SHADOWED'
            Version = 'GIT_VERSION_UNVERIFIED'
            Multiple = 'GIT_MULTIPLE_CANDIDATES'
            Ready = 'GIT_READY'
            Repair = 'INSTALL_OR_REPAIR_GIT'
            Verify = 'VERIFY_GIT_COMMAND_RESOLUTION'
            Artifact = 'HOST_GIT'
            Sort = 60
        }
        node = [pscustomobject]@{
            Check = 'HOST.NODE'
            Missing = 'NODE_MISSING'
            Shadowed = 'NODE_PROJECT_SHADOWED'
            Version = 'NODE_VERSION_UNVERIFIED'
            Multiple = 'NODE_MULTIPLE_CANDIDATES'
            Ready = 'NODE_READY'
            Repair = 'INSTALL_OR_REPAIR_NODE'
            Verify = 'VERIFY_NODE_COMMAND_RESOLUTION'
            Artifact = 'HOST_NODE'
            Sort = 70
        }
        npm = [pscustomobject]@{
            Check = 'HOST.NPM'
            Missing = 'NPM_MISSING'
            Shadowed = 'NPM_PROJECT_SHADOWED'
            Version = 'NPM_VERSION_UNVERIFIED'
            Multiple = 'NPM_MULTIPLE_CANDIDATES'
            Ready = 'NPM_READY'
            Repair = 'INSTALL_OR_REPAIR_NPM'
            Verify = 'VERIFY_NPM_COMMAND_RESOLUTION'
            Artifact = 'HOST_NPM'
            Sort = 80
        }
    }
    foreach ($toolName in $requiredToolNames) {
        $setting = $toolSettings[$toolName]
        $tool = Get-MakerGuardReadinessToolRecord -Environment $HostEnvironment -Name $toolName
        if ($null -eq $tool -or $tool.status -eq 'MISSING') {
            Add-MakerGuardReadinessCheck $checks $setting.Check 'HOST' 'BLOCKED' $setting.Missing
            Add-MakerGuardPreparationAction $actions $seenActionIds $setting.Repair 'HOST' 'REQUIRED' $setting.Missing $setting.Artifact $setting.Sort
            continue
        }
        if ($tool.status -eq 'PROJECT_SHADOWED') {
            Add-MakerGuardReadinessCheck $checks $setting.Check 'HOST' 'BLOCKED' $setting.Shadowed
            Add-MakerGuardPreparationAction $actions $seenActionIds $setting.Verify 'HOST' 'REQUIRED' $setting.Shadowed $setting.Artifact $setting.Sort
            continue
        }
        if ($tool.versionStatus -ne 'PASS' -or $null -eq $tool.version) {
            Add-MakerGuardReadinessCheck $checks $setting.Check 'HOST' 'BLOCKED' $setting.Version
            Add-MakerGuardPreparationAction $actions $seenActionIds $setting.Verify 'HOST' 'REQUIRED' $setting.Version $setting.Artifact $setting.Sort
            continue
        }
        if ([int]$tool.candidateCount -gt 1) {
            Add-MakerGuardReadinessCheck $checks $setting.Check 'HOST' 'ACTION_REQUIRED' $setting.Multiple
            Add-MakerGuardPreparationAction $actions $seenActionIds $setting.Verify 'HOST' 'REQUIRED' $setting.Multiple $setting.Artifact $setting.Sort
            continue
        }
        Add-MakerGuardReadinessCheck $checks $setting.Check 'HOST' 'PASS' $setting.Ready
    }

    $editorConfigParameters = @{
        ProjectRoot = $normalizedProjectPath
        LineEndingPolicy = $LineEndingPolicy
    }
    $editorConfig = Get-MakerGuardEditorConfigObservation @editorConfigParameters
    if ($editorConfig.fileStatus -eq 'MISSING') {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.EDITORCONFIG_FILE' 'CONFIG' 'ACTION_REQUIRED' 'EDITORCONFIG_MISSING'
        Add-MakerGuardPreparationAction $actions $seenActionIds 'CREATE_EDITORCONFIG' 'CONFIG' 'REQUIRED' 'EDITORCONFIG_MISSING' '.editorconfig' 100
    }
    elseif ($editorConfig.fileStatus -ne 'VALID') {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.EDITORCONFIG_FILE' 'CONFIG' 'BLOCKED' ('EDITORCONFIG_{0}' -f $editorConfig.fileStatus)
        Add-MakerGuardPreparationAction $actions $seenActionIds 'REVIEW_EDITORCONFIG' 'CONFIG' 'REQUIRED' 'EDITORCONFIG_UNSAFE' '.editorconfig' 100
    }
    else {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.EDITORCONFIG_FILE' 'CONFIG' 'PASS' 'EDITORCONFIG_UTF8_BOUNDED'
    }

    foreach ($editorProperty in @(
        [pscustomobject]@{ Id = 'CONFIG.EDITORCONFIG_ROOT'; Value = $editorConfig.root; Missing = 'EDITORCONFIG_ROOT_MISSING'; Mismatch = 'EDITORCONFIG_ROOT_MISMATCH'; Ready = 'EDITORCONFIG_ROOT_READY' }
        [pscustomobject]@{ Id = 'CONFIG.EDITORCONFIG_CHARSET'; Value = $editorConfig.charset; Missing = 'EDITORCONFIG_CHARSET_MISSING'; Mismatch = 'EDITORCONFIG_CHARSET_MISMATCH'; Ready = 'EDITORCONFIG_CHARSET_READY' }
        [pscustomobject]@{ Id = 'CONFIG.EDITORCONFIG_LINE_ENDING'; Value = $editorConfig.lineEnding; Missing = 'EDITORCONFIG_LINE_ENDING_MISSING'; Mismatch = 'EDITORCONFIG_LINE_ENDING_MISMATCH'; Ready = 'EDITORCONFIG_LINE_ENDING_READY' }
        [pscustomobject]@{ Id = 'CONFIG.EDITORCONFIG_FINAL_NEWLINE'; Value = $editorConfig.finalNewline; Missing = 'EDITORCONFIG_FINAL_NEWLINE_MISSING'; Mismatch = 'EDITORCONFIG_FINAL_NEWLINE_MISMATCH'; Ready = 'EDITORCONFIG_FINAL_NEWLINE_READY' }
    )) {
        if ($editorProperty.Value -eq 'MATCH') {
            Add-MakerGuardReadinessCheck $checks $editorProperty.Id 'CONFIG' 'PASS' $editorProperty.Ready
        }
        elseif (
            $editorProperty.Id -eq 'CONFIG.EDITORCONFIG_LINE_ENDING' -and
            $LineEndingPolicy -eq 'Unspecified'
        ) {
            Add-MakerGuardReadinessCheck $checks $editorProperty.Id 'CONFIG' 'NOT_APPLICABLE' 'LINE_ENDING_POLICY_UNSPECIFIED'
        }
        elseif ($editorProperty.Value -in @('MISSING', 'MISMATCH')) {
            $reason = if ($editorProperty.Value -eq 'MISSING') {
                $editorProperty.Missing
            }
            else {
                $editorProperty.Mismatch
            }
            Add-MakerGuardReadinessCheck $checks $editorProperty.Id 'CONFIG' 'ACTION_REQUIRED' $reason
            Add-MakerGuardPreparationAction $actions $seenActionIds 'UPDATE_EDITORCONFIG' 'CONFIG' 'REQUIRED' 'EDITORCONFIG_BASELINE_MISMATCH' '.editorconfig' 110
        }
        else {
            Add-MakerGuardReadinessCheck $checks $editorProperty.Id 'CONFIG' 'NOT_APPLICABLE' 'EDITORCONFIG_FILE_NOT_READY'
        }
    }

    $gitAttributesParameters = @{
        ProjectRoot = $normalizedProjectPath
        LineEndingPolicy = $LineEndingPolicy
    }
    $gitAttributes = Get-MakerGuardGitAttributesObservation @gitAttributesParameters
    if ($gitAttributes.fileStatus -eq 'MISSING') {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.GITATTRIBUTES_FILE' 'CONFIG' 'ACTION_REQUIRED' 'GITATTRIBUTES_MISSING'
        Add-MakerGuardPreparationAction $actions $seenActionIds 'CREATE_GITATTRIBUTES' 'CONFIG' 'REQUIRED' 'GITATTRIBUTES_MISSING' '.gitattributes' 120
    }
    elseif ($gitAttributes.fileStatus -ne 'VALID') {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.GITATTRIBUTES_FILE' 'CONFIG' 'BLOCKED' ('GITATTRIBUTES_{0}' -f $gitAttributes.fileStatus)
        Add-MakerGuardPreparationAction $actions $seenActionIds 'REVIEW_GITATTRIBUTES' 'CONFIG' 'REQUIRED' 'GITATTRIBUTES_UNSAFE' '.gitattributes' 120
    }
    else {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.GITATTRIBUTES_FILE' 'CONFIG' 'PASS' 'GITATTRIBUTES_UTF8_BOUNDED'
    }

    if ($LineEndingPolicy -eq 'Unspecified') {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.GITATTRIBUTES_EOL' 'CONFIG' 'NOT_APPLICABLE' 'LINE_ENDING_POLICY_UNSPECIFIED'
    }
    elseif ($gitAttributes.canonicalRule -eq 'MATCH') {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.GITATTRIBUTES_EOL' 'CONFIG' 'PASS' 'GITATTRIBUTES_EOL_READY'
    }
    elseif ($gitAttributes.canonicalRule -in @('MISSING', 'MISMATCH')) {
        $gitAttributesReason = if ($gitAttributes.canonicalRule -eq 'MISSING') {
            'GITATTRIBUTES_EOL_MISSING'
        }
        else {
            'GITATTRIBUTES_EOL_MISMATCH'
        }
        Add-MakerGuardReadinessCheck $checks 'CONFIG.GITATTRIBUTES_EOL' 'CONFIG' 'ACTION_REQUIRED' $gitAttributesReason
        Add-MakerGuardPreparationAction $actions $seenActionIds 'UPDATE_GITATTRIBUTES' 'CONFIG' 'REQUIRED' 'GITATTRIBUTES_BASELINE_MISMATCH' '.gitattributes' 130
    }
    else {
        Add-MakerGuardReadinessCheck $checks 'CONFIG.GITATTRIBUTES_EOL' 'CONFIG' 'NOT_APPLICABLE' 'GITATTRIBUTES_FILE_NOT_READY'
    }

    $dependencySummary = [ordered]@{
        applicable = $nodeProfile
        packageJsonStatus = 'NOT_CHECKED'
        declaredPackageManager = 'NOT_CHECKED'
        effectivePackageManager = 'NOT_CHECKED'
        lockfileStatus = 'NOT_CHECKED'
        directDeclaredCount = 0
        nodeModulesStatus = 'NOT_CHECKED'
        nodeEngineStatus = 'NOT_CHECKED'
    }
    if (-not $nodeProfile) {
        foreach ($dependencyCheckId in @(
            'DEPENDENCY.PACKAGE_JSON',
            'DEPENDENCY.PACKAGE_MANAGER',
            'DEPENDENCY.LOCKFILE',
            'DEPENDENCY.NODE_ENGINE',
            'DEPENDENCY.INSTALLED_TREE'
        )) {
            Add-MakerGuardReadinessCheck $checks $dependencyCheckId 'DEPENDENCY' 'NOT_APPLICABLE' 'NODE_PROFILE_NOT_SELECTED'
        }
    }
    else {
        $dependencyProbeParameters = @{
            ProjectRoot = $normalizedProjectPath
            HostProbe = $HostEnvironment
        }
        $dependencyResult = Get-MakerGuardNodeProjectProbe @dependencyProbeParameters
        $dependency = $dependencyResult.dependencies
        $findingCodes = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::Ordinal
        )
        foreach ($finding in @($dependencyResult.findings)) {
            [void]$findingCodes.Add([string]$finding.code)
        }

        $dependencySummary.packageJsonStatus = [string]$dependency.packageJsonStatus
        $dependencySummary.declaredPackageManager = [string]$dependency.declaredPackageManager.name
        $dependencySummary.effectivePackageManager = [string]$dependency.effectivePackageManager
        $dependencySummary.lockfileStatus = [string]$dependency.lockfileStatus
        $dependencySummary.directDeclaredCount = [int]$dependency.nodeModules.directDeclaredCount

        if ($dependency.packageJsonStatus -eq 'NOT_FOUND') {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_JSON' 'DEPENDENCY' 'ACTION_REQUIRED' 'PACKAGE_JSON_MISSING'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'CREATE_PACKAGE_JSON' 'DEPENDENCY' 'REQUIRED' 'PACKAGE_JSON_MISSING' 'package.json' 200
        }
        elseif (
            $dependency.packageJsonStatus -ne 'VALID' -or
            $findingCodes.Contains('DEPENDENCY.DECLARATION_SHAPE_INVALID') -or
            $findingCodes.Contains('DEPENDENCY.SPEC_VALUE_INVALID') -or
            $findingCodes.Contains('DEPENDENCY.DIRECT_DEPENDENCY_LIMIT_EXCEEDED')
        ) {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_JSON' 'DEPENDENCY' 'BLOCKED' 'PACKAGE_JSON_INVALID'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'REPAIR_PACKAGE_JSON' 'DEPENDENCY' 'REQUIRED' 'PACKAGE_JSON_INVALID' 'package.json' 200
        }
        else {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_JSON' 'DEPENDENCY' 'PASS' 'PACKAGE_JSON_READY'
        }

        if ($dependency.packageJsonStatus -ne 'VALID') {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_MANAGER' 'DEPENDENCY' 'NOT_APPLICABLE' 'PACKAGE_JSON_NOT_READY'
        }
        elseif (
            $dependency.declaredPackageManager.name -in @('pnpm', 'yarn', 'bun') -or
            @($dependency.detectedManagers | Where-Object { $_ -ne 'npm' }).Count -gt 0 -or
            $findingCodes.Contains('DEPENDENCY.MULTIPLE_PACKAGE_MANAGERS')
        ) {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_MANAGER' 'DEPENDENCY' 'BLOCKED' 'PACKAGE_MANAGER_NOT_NPM'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'SELECT_SUPPORTED_NODE_PROFILE' 'DEPENDENCY' 'REQUIRED' 'PACKAGE_MANAGER_NOT_NPM' 'package.json' 210
        }
        elseif ($dependency.declaredPackageManager.name -eq 'UNSPECIFIED') {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_MANAGER' 'DEPENDENCY' 'ACTION_REQUIRED' 'PACKAGE_MANAGER_UNSPECIFIED'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'DECLARE_NPM_PACKAGE_MANAGER' 'DEPENDENCY' 'REQUIRED' 'PACKAGE_MANAGER_UNSPECIFIED' 'package.json' 210
        }
        elseif ($dependency.declaredPackageManager.name -eq 'UNKNOWN') {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_MANAGER' 'DEPENDENCY' 'ACTION_REQUIRED' 'PACKAGE_MANAGER_INVALID'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'DECLARE_NPM_PACKAGE_MANAGER' 'DEPENDENCY' 'REQUIRED' 'PACKAGE_MANAGER_INVALID' 'package.json' 210
        }
        elseif (
            $findingCodes.Contains('DEPENDENCY.DECLARED_MANAGER_MISMATCH') -or
            $findingCodes.Contains('DEPENDENCY.NPM_VERSION_MISMATCH')
        ) {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_MANAGER' 'DEPENDENCY' 'BLOCKED' 'PACKAGE_MANAGER_MISMATCH'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'DECLARE_NPM_PACKAGE_MANAGER' 'DEPENDENCY' 'REQUIRED' 'PACKAGE_MANAGER_MISMATCH' 'package.json' 210
        }
        else {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.PACKAGE_MANAGER' 'DEPENDENCY' 'PASS' 'NPM_PACKAGE_MANAGER_READY'
        }

        if ($dependency.packageJsonStatus -ne 'VALID') {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.LOCKFILE' 'DEPENDENCY' 'NOT_APPLICABLE' 'PACKAGE_JSON_NOT_READY'
        }
        elseif (
            $findingCodes.Contains('DEPENDENCY.MULTIPLE_PACKAGE_MANAGERS') -or
            @($dependency.detectedManagers | Where-Object { $_ -ne 'npm' }).Count -gt 0
        ) {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.LOCKFILE' 'DEPENDENCY' 'BLOCKED' 'LOCKFILE_MANAGER_CONFLICT'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'RESOLVE_LOCKFILE_CONFLICT' 'DEPENDENCY' 'REQUIRED' 'LOCKFILE_MANAGER_CONFLICT' 'NODE_DEPENDENCIES' 220
        }
        elseif ($findingCodes.Contains('DEPENDENCY.MULTIPLE_NPM_LOCKFILES')) {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.LOCKFILE' 'DEPENDENCY' 'ACTION_REQUIRED' 'MULTIPLE_NPM_LOCKFILES'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'RESOLVE_LOCKFILE_CONFLICT' 'DEPENDENCY' 'REQUIRED' 'MULTIPLE_NPM_LOCKFILES' 'NODE_DEPENDENCIES' 220
        }
        elseif ($dependency.lockfileStatus -in @('INVALID', 'MISMATCH', 'PARTIAL')) {
            $lockReason = if ($dependency.lockfileStatus -eq 'MISMATCH') {
                'LOCKFILE_PACKAGE_MISMATCH'
            }
            elseif ($dependency.lockfileStatus -eq 'PARTIAL') {
                'LOCKFILE_ROOT_UNVERIFIED'
            }
            else {
                'LOCKFILE_INVALID'
            }
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.LOCKFILE' 'DEPENDENCY' 'BLOCKED' $lockReason
            Add-MakerGuardPreparationAction $actions $seenActionIds 'REPAIR_NPM_LOCKFILE' 'DEPENDENCY' 'REQUIRED' $lockReason 'package-lock.json' 220
        }
        elseif (
            $dependency.lockfileStatus -eq 'NOT_FOUND' -and
            [int]$dependency.nodeModules.directDeclaredCount -gt 0
        ) {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.LOCKFILE' 'DEPENDENCY' 'ACTION_REQUIRED' 'LOCKFILE_MISSING'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'GENERATE_NPM_LOCKFILE' 'DEPENDENCY' 'REQUIRED' 'LOCKFILE_MISSING' 'package-lock.json' 220
        }
        elseif ($dependency.lockfileStatus -eq 'NOT_FOUND') {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.LOCKFILE' 'DEPENDENCY' 'PASS' 'LOCKFILE_NOT_REQUIRED_NO_DEPENDENCIES'
        }
        else {
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.LOCKFILE' 'DEPENDENCY' 'PASS' 'NPM_LOCKFILE_READY'
        }

        if ($dependency.packageJsonStatus -ne 'VALID') {
            $dependencySummary.nodeEngineStatus = 'NOT_CHECKED'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.NODE_ENGINE' 'DEPENDENCY' 'NOT_APPLICABLE' 'PACKAGE_JSON_NOT_READY'
        }
        elseif (-not [bool]$dependency.nodeEngine.declared) {
            $dependencySummary.nodeEngineStatus = 'NOT_DECLARED'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.NODE_ENGINE' 'DEPENDENCY' 'PASS' 'NODE_ENGINE_NOT_DECLARED'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'DECLARE_NODE_ENGINE' 'DEPENDENCY' 'GUIDANCE' 'NODE_ENGINE_NOT_DECLARED' 'package.json' 230
        }
        elseif ($dependency.nodeEngine.comparison -eq 'PASS') {
            $dependencySummary.nodeEngineStatus = 'READY'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.NODE_ENGINE' 'DEPENDENCY' 'PASS' 'NODE_ENGINE_READY'
        }
        else {
            $dependencySummary.nodeEngineStatus = if ($dependency.nodeEngine.comparison -eq 'FAIL') {
                'MISMATCH'
            }
            else {
                'UNVERIFIED'
            }
            $engineReason = if ($dependency.nodeEngine.comparison -eq 'FAIL') {
                'NODE_ENGINE_MISMATCH'
            }
            else {
                'NODE_ENGINE_UNVERIFIED'
            }
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.NODE_ENGINE' 'DEPENDENCY' 'BLOCKED' $engineReason
            Add-MakerGuardPreparationAction $actions $seenActionIds 'ALIGN_NODE_VERSION' 'DEPENDENCY' 'REQUIRED' $engineReason 'HOST_NODE' 230
        }

        $nodeModules = $dependency.nodeModules
        if ($dependency.packageJsonStatus -ne 'VALID') {
            $dependencySummary.nodeModulesStatus = 'NOT_CHECKED'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.INSTALLED_TREE' 'DEPENDENCY' 'NOT_APPLICABLE' 'PACKAGE_JSON_NOT_READY'
        }
        elseif ([int]$nodeModules.directDeclaredCount -eq 0) {
            $dependencySummary.nodeModulesStatus = 'NOT_REQUIRED'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.INSTALLED_TREE' 'DEPENDENCY' 'PASS' 'NODE_MODULES_NOT_REQUIRED_NO_DEPENDENCIES'
        }
        elseif ([int]$nodeModules.reparsePointSkippedCount -gt 0) {
            $dependencySummary.nodeModulesStatus = 'UNVERIFIED'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.INSTALLED_TREE' 'DEPENDENCY' 'BLOCKED' 'NODE_MODULES_REPARSE_UNVERIFIED'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'REVIEW_DEPENDENCY_VERSION_RANGES' 'DEPENDENCY' 'REQUIRED' 'NODE_MODULES_REPARSE_UNVERIFIED' 'node_modules' 240
        }
        elseif (
            [int]$nodeModules.invalidMetadataCount -gt 0 -or
            [int]$nodeModules.confirmedVersionMismatchCount -gt 0
        ) {
            $dependencySummary.nodeModulesStatus = 'INVALID'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.INSTALLED_TREE' 'DEPENDENCY' 'BLOCKED' 'NODE_MODULES_INVALID'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'REPAIR_NODE_MODULES' 'DEPENDENCY' 'REQUIRED' 'NODE_MODULES_INVALID' 'node_modules' 240
        }
        elseif ([int]$nodeModules.missingCount -gt 0) {
            $dependencySummary.nodeModulesStatus = 'MISSING'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.INSTALLED_TREE' 'DEPENDENCY' 'ACTION_REQUIRED' 'NODE_MODULES_MISSING'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'INSTALL_NPM_DEPENDENCIES' 'DEPENDENCY' 'REQUIRED' 'NODE_MODULES_MISSING' 'node_modules' 240
        }
        elseif ([int]$nodeModules.rangeComparisonSkippedCount -gt 0) {
            $dependencySummary.nodeModulesStatus = 'UNVERIFIED'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.INSTALLED_TREE' 'DEPENDENCY' 'BLOCKED' 'DEPENDENCY_RANGE_UNVERIFIED'
            Add-MakerGuardPreparationAction $actions $seenActionIds 'REVIEW_DEPENDENCY_VERSION_RANGES' 'DEPENDENCY' 'REQUIRED' 'DEPENDENCY_RANGE_UNVERIFIED' 'NODE_DEPENDENCIES' 240
        }
        else {
            $dependencySummary.nodeModulesStatus = 'READY'
            Add-MakerGuardReadinessCheck $checks 'DEPENDENCY.INSTALLED_TREE' 'DEPENDENCY' 'PASS' 'NODE_MODULES_READY'
        }
    }

    if ($powerShellProfile) {
        Add-MakerGuardReadinessCheck $checks 'SHELL.SAFE_ARGV_POLICY' 'SHELL' 'GUIDANCE' 'POWERSHELL_SAFE_ARGV_POLICY'
        Add-MakerGuardPreparationAction $actions $seenActionIds 'USE_POWERSHELL_SAFE_ARGV' 'SHELL' 'GUIDANCE' 'POWERSHELL_SAFE_ARGV_POLICY' 'POWERSHELL_SCRIPTS' 300
    }
    else {
        Add-MakerGuardReadinessCheck $checks 'SHELL.SAFE_ARGV_POLICY' 'SHELL' 'NOT_APPLICABLE' 'POWERSHELL_PROFILE_NOT_SELECTED'
    }

    $statusCounts = [ordered]@{}
    foreach ($statusName in @(
        'PASS', 'ACTION_REQUIRED', 'DECISION_REQUIRED', 'BLOCKED',
        'NOT_APPLICABLE', 'GUIDANCE'
    )) {
        $statusCounts[$statusName] = @($checks | Where-Object status -eq $statusName).Count
    }
    $readiness = if ($statusCounts.BLOCKED -gt 0) {
        'BLOCKED'
    }
    elseif ($statusCounts.DECISION_REQUIRED -gt 0) {
        'DECISIONS_REQUIRED'
    }
    elseif ($statusCounts.ACTION_REQUIRED -gt 0) {
        'ACTIONS_REQUIRED'
    }
    else {
        'READY'
    }

    $orderedActions = [System.Collections.Generic.List[object]]::new()
    $sequence = 0
    foreach ($action in @($actions | Sort-Object sortOrder, actionId)) {
        $sequence++
        [void]$orderedActions.Add([pscustomobject][ordered]@{
            sequence = $sequence
            actionId = $action.actionId
            category = $action.category
            requirement = $action.requirement
            reasonCode = $action.reasonCode
            artifact = $action.artifact
        })
    }
    if ($checks.Count -gt 64 -or $orderedActions.Count -gt 32) {
        throw 'PREFLIGHT_RESULT_BUDGET_EXCEEDED'
    }

    return [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        preflightVersion = 'V1.8-B1-R0'
        ok = $true
        generatedAt = $GeneratedAt.ToUniversalTime().ToString('o')
        mode = 'READ_ONLY'
        inputs = [pscustomobject][ordered]@{
            projectType = $ProjectType
            targetPlatform = $TargetPlatform
            lineEndingPolicy = $LineEndingPolicy
        }
        project = [pscustomobject][ordered]@{
            pathKind = 'LOCAL_DIRECTORY'
            pathFingerprint = Get-MakerGuardSha256Text -Text $normalizedProjectPath.ToLowerInvariant()
            containsNonAscii = [bool]($normalizedProjectPath -match '[^\x00-\x7F]')
        }
        environment = $HostEnvironment
        configuration = [pscustomobject][ordered]@{
            editorConfig = $editorConfig
            gitAttributes = $gitAttributes
        }
        dependencies = [pscustomobject]$dependencySummary
        readiness = $readiness
        overallDisposition = if ($readiness -eq 'READY') { 'CONTINUE' } else { 'HOLD' }
        checks = @($checks)
        preparationPlan = @($orderedActions)
        summary = [pscustomobject][ordered]@{
            passCount = $statusCounts.PASS
            actionRequiredCount = $statusCounts.ACTION_REQUIRED
            decisionRequiredCount = $statusCounts.DECISION_REQUIRED
            blockedCount = $statusCounts.BLOCKED
            notApplicableCount = $statusCounts.NOT_APPLICABLE
            guidanceCount = $statusCounts.GUIDANCE
            requiredActionCount = @($orderedActions | Where-Object requirement -eq 'REQUIRED').Count
            guidanceActionCount = @($orderedActions | Where-Object requirement -eq 'GUIDANCE').Count
        }
        limitations = @(
            'ROOT_CONFIG_ONLY',
            'NO_PROJECT_CODE_EXECUTION',
            'NO_PACKAGE_SCRIPT_PARSING',
            'NO_FULL_EDITORCONFIG_OVERRIDE_PROOF',
            'NO_FULL_GITATTRIBUTES_OVERRIDE_PROOF'
        )
        safety = [pscustomobject][ordered]@{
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
}
