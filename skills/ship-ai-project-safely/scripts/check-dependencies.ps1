Set-StrictMode -Version Latest

function Get-MakerGuardJsonProperty {
    [CmdletBinding()]
    param(
        [AllowNull()][object]$InputObject,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Name
    )

    if ($null -eq $InputObject) {
        return $null
    }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) {
            return $InputObject[$Name]
        }
        return $null
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
}

function Read-MakerGuardJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$AsHashtable,
        [ValidateRange(1, 134217728)][long]$MaxBytes = 2097152
    )

    $fileInfo = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($fileInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw [System.IO.InvalidDataException]::new('JSON_FILE_REPARSE_POINT')
    }
    if ($fileInfo.Length -gt $MaxBytes) {
        throw [System.IO.InvalidDataException]::new('JSON_FILE_TOO_LARGE')
    }
    $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $text = [System.IO.File]::ReadAllText($Path, $strictUtf8)
    if ($AsHashtable) {
        return ($text | ConvertFrom-Json -Depth 100 -AsHashtable)
    }
    return ($text | ConvertFrom-Json -Depth 100)
}

function Get-MakerGuardStringMap {
    [CmdletBinding()]
    param(
        [AllowNull()][object]$InputObject,
        [Parameter(Mandatory)][string]$Name
    )

    $result = [ordered]@{}
    $section = Get-MakerGuardJsonProperty -InputObject $InputObject -Name $Name
    if ($null -eq $section) {
        return ,$result
    }
    if ($section -is [System.Collections.IDictionary]) {
        foreach ($key in $section.Keys) {
            $result[[string]$key] = [string]$section[$key]
        }
        return ,$result
    }
    if ($section -isnot [System.Management.Automation.PSCustomObject]) {
        return ,$result
    }
    foreach ($property in $section.PSObject.Properties) {
        $result[$property.Name] = [string]$property.Value
    }
    return ,$result
}

function ConvertTo-MakerGuardVersionParts {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Version)

    $trimmed = $Version.Trim()
    $match = [regex]::Match(
        $trimmed,
        '^[vV]?(\d+)(?:\.(\d+))?(?:\.(\d+))?([+-][0-9A-Za-z.-]+)?$'
    )
    if (-not $match.Success) {
        return $null
    }

    $componentCount = 1
    if ($match.Groups[2].Success) {
        $componentCount = 2
    }
    if ($match.Groups[3].Success) {
        $componentCount = 3
    }

    return [pscustomobject]@{
        major = [int]$match.Groups[1].Value
        minor = if ($match.Groups[2].Success) { [int]$match.Groups[2].Value } else { 0 }
        patch = if ($match.Groups[3].Success) { [int]$match.Groups[3].Value } else { 0 }
        componentCount = $componentCount
        hasSuffix = $match.Groups[4].Success
        raw = $trimmed
    }
}

function Compare-MakerGuardVersionParts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Left,
        [Parameter(Mandatory)][object]$Right
    )

    foreach ($propertyName in @('major', 'minor', 'patch')) {
        if ($Left.$propertyName -lt $Right.$propertyName) {
            return -1
        }
        if ($Left.$propertyName -gt $Right.$propertyName) {
            return 1
        }
    }
    return 0
}

function Test-MakerGuardSingleVersionRange {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Actual,
        [Parameter(Mandatory)][string]$Token
    )

    $trimmed = $Token.Trim()
    if ($trimmed -in @('*', 'x', 'X')) {
        return [pscustomobject]@{ comparable = $true; satisfied = $true }
    }
    if ($trimmed -match '\s+-\s+') {
        return [pscustomobject]@{ comparable = $false; satisfied = $false }
    }

    $prefix = ''
    $versionText = $trimmed
    $prefixMatch = [regex]::Match($trimmed, '^(\^|~|>=|<=|>|<|=)(.+)$')
    if ($prefixMatch.Success) {
        $prefix = $prefixMatch.Groups[1].Value
        $versionText = $prefixMatch.Groups[2].Value.Trim()
    }

    $hasWildcard = $versionText -match '(?i)(?:^|\.)(x|\*)$'
    if ($hasWildcard) {
        $versionText = [regex]::Replace($versionText, '(?i)(?:\.)?(x|\*)$', '')
    }
    $expected = ConvertTo-MakerGuardVersionParts -Version $versionText
    if ($null -eq $expected -or $Actual.hasSuffix -or $expected.hasSuffix) {
        if (
            $prefix -in @('', '=') -and
            $Actual.raw.Equals($versionText, [System.StringComparison]::OrdinalIgnoreCase)
        ) {
            return [pscustomobject]@{ comparable = $true; satisfied = $true }
        }
        return [pscustomobject]@{ comparable = $false; satisfied = $false }
    }

    $comparison = Compare-MakerGuardVersionParts -Left $Actual -Right $expected
    if ($prefix -eq '>=') {
        return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -ge 0) }
    }
    if ($prefix -eq '>') {
        return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -gt 0) }
    }
    if ($prefix -eq '<=') {
        return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -le 0) }
    }
    if ($prefix -eq '<') {
        return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -lt 0) }
    }
    if ($prefix -eq '^') {
        $upper = [pscustomobject]@{ major = 0; minor = 0; patch = 0 }
        if ($expected.major -gt 0) {
            $upper.major = $expected.major + 1
        }
        elseif ($expected.minor -gt 0) {
            $upper.minor = $expected.minor + 1
        }
        elseif ($expected.componentCount -lt 3) {
            $upper.minor = 1
        }
        else {
            $upper.patch = $expected.patch + 1
        }
        $belowUpper = (Compare-MakerGuardVersionParts -Left $Actual -Right $upper) -lt 0
        return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -ge 0 -and $belowUpper) }
    }
    if ($prefix -eq '~') {
        $upper = if ($expected.componentCount -eq 1) {
            [pscustomobject]@{ major = $expected.major + 1; minor = 0; patch = 0 }
        }
        else {
            [pscustomobject]@{ major = $expected.major; minor = $expected.minor + 1; patch = 0 }
        }
        $belowUpper = (Compare-MakerGuardVersionParts -Left $Actual -Right $upper) -lt 0
        return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -ge 0 -and $belowUpper) }
    }

    if ($hasWildcard -or $expected.componentCount -lt 3) {
        $upper = if ($expected.componentCount -eq 1) {
            [pscustomobject]@{ major = $expected.major + 1; minor = 0; patch = 0 }
        }
        else {
            [pscustomobject]@{ major = $expected.major; minor = $expected.minor + 1; patch = 0 }
        }
        $belowUpper = (Compare-MakerGuardVersionParts -Left $Actual -Right $upper) -lt 0
        return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -ge 0 -and $belowUpper) }
    }

    return [pscustomobject]@{ comparable = $true; satisfied = ($comparison -eq 0) }
}

function Test-MakerGuardVersionRange {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ActualVersion,
        [Parameter(Mandatory)][string]$Range
    )

    $actual = ConvertTo-MakerGuardVersionParts -Version $ActualVersion
    if ($null -eq $actual) {
        return [pscustomobject]@{ comparable = $false; satisfied = $false }
    }

    $normalizedRange = [regex]::Replace($Range.Trim(), '(\^|~|>=|<=|>|<|=)\s+', '$1')
    $alternatives = @($normalizedRange -split '\s*\|\|\s*')
    $sawUnsupported = $false
    foreach ($alternative in $alternatives) {
        if ([string]::IsNullOrWhiteSpace($alternative)) {
            $sawUnsupported = $true
            continue
        }
        if ($alternative -match '\s+-\s+') {
            $sawUnsupported = $true
            continue
        }
        $tokens = @($alternative.Trim() -split '\s+' | Where-Object { $_.Length -gt 0 })
        $alternativeSupported = $true
        $alternativeSatisfied = $true
        foreach ($token in $tokens) {
            $result = Test-MakerGuardSingleVersionRange -Actual $actual -Token $token
            if (-not $result.comparable) {
                $alternativeSupported = $false
                $sawUnsupported = $true
                break
            }
            if (-not $result.satisfied) {
                $alternativeSatisfied = $false
            }
        }
        if ($alternativeSupported -and $alternativeSatisfied) {
            return [pscustomobject]@{ comparable = $true; satisfied = $true }
        }
    }

    if ($sawUnsupported) {
        return [pscustomobject]@{ comparable = $false; satisfied = $false }
    }
    return [pscustomobject]@{ comparable = $true; satisfied = $false }
}

function Get-MakerGuardToolRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$HostProbe,
        [Parameter(Mandatory)][string]$Name
    )

    return @($HostProbe.tools | Where-Object { $_.name -eq $Name }) | Select-Object -First 1
}

function Get-MakerGuardNodeProjectProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][object]$HostProbe
    )

    $findings = [System.Collections.Generic.List[object]]::new()
    $packageJsonPath = Join-Path $ProjectRoot 'package.json'
    if (-not (Test-Path -LiteralPath $packageJsonPath -PathType Leaf)) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NOT_NODE_PROJECT' `
            -Category 'DEPENDENCY' -Severity 'INFO' -Title '未识别到 Node 项目' `
            -Explanation '项目根目录没有 package.json，因此本小块不检查 Node 依赖。' `
            -SafeAction '如果 package.json 在子目录，请将该子目录作为 ProjectPath 重新检查。' `
            -Evidence @('PACKAGE_JSON_NOT_FOUND')
        return [pscustomobject][ordered]@{
            dependencies = [pscustomobject][ordered]@{
                applicable = $false
                packageJsonStatus = 'NOT_FOUND'
                declaredPackageManager = [pscustomobject]@{ name = 'UNSPECIFIED'; versionFingerprint = $null }
                effectivePackageManager = 'UNDETERMINED'
                packageManagerVersionComparison = 'SKIP'
                detectedLockfiles = @()
                detectedManagers = @()
                lockfileStatus = 'NOT_APPLICABLE'
                lockfileRootSpecMismatchCount = 0
                nodeModules = [pscustomobject]@{
                    present = $false
                    directDeclaredCount = 0
                    metadataCheckedCount = 0
                    missingCount = 0
                    optionalMissingCount = 0
                    invalidMetadataCount = 0
                    confirmedVersionMismatchCount = 0
                    rangeComparisonSkippedCount = 0
                    reparsePointSkippedCount = 0
                }
                nodeEngine = [pscustomobject]@{
                    declared = $false
                    rangeFingerprint = $null
                    currentVersion = $null
                    comparison = 'SKIP'
                }
            }
            findings = @($findings)
        }
    }

    try {
        $packageJson = Read-MakerGuardJsonFile -Path $packageJsonPath
    }
    catch {
        $packageJsonTooLarge = $_.Exception.Message -eq 'JSON_FILE_TOO_LARGE'
        $packageJsonIsReparsePoint = $_.Exception.Message -eq 'JSON_FILE_REPARSE_POINT'
        Add-MakerGuardFinding -Findings $findings `
            -Code $(if ($packageJsonTooLarge) {
                'DEPENDENCY.PACKAGE_JSON_TOO_LARGE'
            } elseif ($packageJsonIsReparsePoint) {
                'DEPENDENCY.PACKAGE_JSON_REPARSE_REFUSED'
            } else {
                'DEPENDENCY.PACKAGE_JSON_INVALID'
            }) `
            -Category 'DEPENDENCY' -Severity 'ERROR' `
            -Title $(if ($packageJsonTooLarge) {
                'package.json 超过只读诊断上限'
            } elseif ($packageJsonIsReparsePoint) {
                'package.json 是符号链接或重解析点'
            } else {
                'package.json 无法解析'
            }) `
            -Explanation $(if ($packageJsonTooLarge) {
                'package.json 超过 2 MiB，为避免异常输入消耗过多内存，本次未读取内容。'
            } elseif ($packageJsonIsReparsePoint) {
                '为避免越界读取项目外文件，本次没有跟随该链接。'
            } else {
                'package.json 不是严格 UTF-8 JSON，或 JSON 结构已损坏。'
            }) `
            -SafeAction $(if ($packageJsonTooLarge) {
                '先确认文件是否被误写入大量数据，不要直接重装依赖。'
            } elseif ($packageJsonIsReparsePoint) {
                '先核对链接目标是否属于获批项目范围，不要直接跟随。'
            } else {
                '先修复 package.json 的编码或 JSON 语法，不要重装依赖。'
            }) `
            -Evidence @($(if ($packageJsonTooLarge) {
                'PACKAGE_JSON_SIZE_LIMIT_EXCEEDED'
            } elseif ($packageJsonIsReparsePoint) {
                'PACKAGE_JSON_REPARSE_POINT'
            } else {
                'PACKAGE_JSON_PARSE_FAILED'
            }))
        return [pscustomobject][ordered]@{
            dependencies = [pscustomobject][ordered]@{
                applicable = $true
                packageJsonStatus = 'INVALID'
                declaredPackageManager = [pscustomobject]@{ name = 'UNSPECIFIED'; versionFingerprint = $null }
                effectivePackageManager = 'UNDETERMINED'
                packageManagerVersionComparison = 'SKIP'
                detectedLockfiles = @()
                detectedManagers = @()
                lockfileStatus = 'NOT_CHECKED'
                lockfileRootSpecMismatchCount = 0
                nodeModules = [pscustomobject]@{
                    present = (Test-Path -LiteralPath (Join-Path $ProjectRoot 'node_modules') -PathType Container)
                    directDeclaredCount = 0
                    metadataCheckedCount = 0
                    missingCount = 0
                    optionalMissingCount = 0
                    invalidMetadataCount = 0
                    confirmedVersionMismatchCount = 0
                    rangeComparisonSkippedCount = 0
                    reparsePointSkippedCount = 0
                }
                nodeEngine = [pscustomobject]@{
                    declared = $false
                    rangeFingerprint = $null
                    currentVersion = $null
                    comparison = 'SKIP'
                }
            }
            findings = @($findings)
        }
    }

    $dependencyGroups = [ordered]@{}
    $invalidDependencySectionCount = 0
    $invalidDependencySpecValueCount = 0
    foreach ($dependencyGroupName in @(
        'dependencies',
        'devDependencies',
        'optionalDependencies',
        'peerDependencies'
    )) {
        $dependencySection = Get-MakerGuardJsonProperty -InputObject $packageJson -Name $dependencyGroupName
        if (
            $null -ne $dependencySection -and
            $dependencySection -isnot [System.Collections.IDictionary] -and
            $dependencySection -isnot [System.Management.Automation.PSCustomObject]
        ) {
            $invalidDependencySectionCount++
        }
        elseif ($dependencySection -is [System.Collections.IDictionary]) {
            foreach ($key in $dependencySection.Keys) {
                if (
                    $dependencySection[$key] -isnot [string] -or
                    [string]::IsNullOrWhiteSpace([string]$dependencySection[$key])
                ) {
                    $invalidDependencySpecValueCount++
                }
            }
        }
        elseif ($dependencySection -is [System.Management.Automation.PSCustomObject]) {
            foreach ($property in $dependencySection.PSObject.Properties) {
                if (
                    $property.Value -isnot [string] -or
                    [string]::IsNullOrWhiteSpace([string]$property.Value)
                ) {
                    $invalidDependencySpecValueCount++
                }
            }
        }
        $dependencyGroups[$dependencyGroupName] = Get-MakerGuardStringMap `
            -InputObject $packageJson -Name $dependencyGroupName
    }
    if ($invalidDependencySectionCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.DECLARATION_SHAPE_INVALID' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title '依赖声明不是 JSON 对象' `
            -Explanation ('package.json 中有 {0} 个依赖分组不是“包名: 版本”对象。' -f `
                $invalidDependencySectionCount) `
            -SafeAction '先修复 package.json 结构，不要安装依赖或修改业务代码。' `
            -Evidence @('DEPENDENCY_SECTION_NOT_OBJECT')
    }
    if ($invalidDependencySpecValueCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.SPEC_VALUE_INVALID' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title '依赖版本声明不是非空字符串' `
            -Explanation ('package.json 中有 {0} 个依赖值不是可解释的版本声明。' -f `
                $invalidDependencySpecValueCount) `
            -SafeAction '先修复 package.json 的依赖值，不要让包管理器猜测。' `
            -Evidence @('DEPENDENCY_SPEC_NOT_STRING')
    }
    $directSpecs = [ordered]@{}
    foreach ($directGroupName in @('dependencies', 'devDependencies', 'optionalDependencies')) {
        $group = $dependencyGroups[$directGroupName]
        foreach ($name in $group.Keys) {
            if ($directGroupName -eq 'optionalDependencies' -or -not $directSpecs.Contains($name)) {
                $directSpecs[$name] = $group[$name]
            }
        }
    }
    $optionalDependencyNames = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )
    foreach ($name in $dependencyGroups.optionalDependencies.Keys) {
        [void]$optionalDependencyNames.Add($name)
    }
    $requiredDirectCount = @(
        $directSpecs.Keys | Where-Object { -not $optionalDependencyNames.Contains([string]$_) }
    ).Count
    $directDependencyLimit = 5000
    $directDependencyLimitExceeded = $directSpecs.Count -gt $directDependencyLimit
    if ($directDependencyLimitExceeded) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.DIRECT_DEPENDENCY_LIMIT_EXCEEDED' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title '直接依赖数量超过诊断上限' `
            -Explanation ('项目声明了 {0} 个直接依赖，超过 D1 的 {1} 个检查上限。' -f `
                $directSpecs.Count, $directDependencyLimit) `
            -SafeAction '先确认 package.json 是否被异常生成；本次不会遍历 node_modules。' `
            -Evidence @('DIRECT_DEPENDENCY_COUNT_LIMIT_EXCEEDED')
    }

    $packageManagerValue = [string](Get-MakerGuardJsonProperty -InputObject $packageJson -Name 'packageManager')
    $declaredManagerName = 'UNSPECIFIED'
    $declaredManagerVersion = $null
    if (-not [string]::IsNullOrWhiteSpace($packageManagerValue)) {
        $managerMatch = [regex]::Match(
            $packageManagerValue,
            '^(npm|pnpm|yarn|bun)@([0-9][0-9A-Za-z.+_-]{0,159})$',
            'IgnoreCase'
        )
        if ($managerMatch.Success) {
            $declaredManagerName = $managerMatch.Groups[1].Value.ToLowerInvariant()
            $declaredManagerVersion = $managerMatch.Groups[2].Value
        }
        else {
            $declaredManagerName = 'UNKNOWN'
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.PACKAGE_MANAGER_UNRECOGNIZED' `
                -Category 'DEPENDENCY' -Severity 'WARNING' -Title 'packageManager 字段无法识别' `
                -Explanation 'packageManager 没有使用 npm、pnpm、yarn 或 bun@version 格式。' `
                -SafeAction '确认项目实际使用的包管理器，再统一声明和 lockfile。' `
                -Evidence @('PACKAGE_MANAGER_FIELD_UNRECOGNIZED')
        }
    }

    $lockfileDefinitions = @(
        [pscustomobject]@{ File = 'npm-shrinkwrap.json'; Manager = 'npm' }
        [pscustomobject]@{ File = 'package-lock.json'; Manager = 'npm' }
        [pscustomobject]@{ File = 'pnpm-lock.yaml'; Manager = 'pnpm' }
        [pscustomobject]@{ File = 'yarn.lock'; Manager = 'yarn' }
        [pscustomobject]@{ File = 'bun.lock'; Manager = 'bun' }
        [pscustomobject]@{ File = 'bun.lockb'; Manager = 'bun' }
    )
    $detectedLockfiles = [System.Collections.Generic.List[string]]::new()
    $managerSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($definition in $lockfileDefinitions) {
        if (Test-Path -LiteralPath (Join-Path $ProjectRoot $definition.File) -PathType Leaf) {
            [void]$detectedLockfiles.Add($definition.File)
            [void]$managerSet.Add($definition.Manager)
        }
    }
    $detectedManagers = @($managerSet | Sort-Object)
    if ($detectedManagers.Count -gt 1) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.MULTIPLE_PACKAGE_MANAGERS' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title '项目同时留有多种包管理器的 lockfile' `
            -Explanation '不同 lockfile 可能导致不同人安装出不同的依赖树。' `
            -SafeAction '先确认唯一包管理器，再由人工决定保留哪个 lockfile。' `
            -Evidence @('MULTIPLE_LOCKFILE_FAMILIES')
    }
    if ($detectedLockfiles.Contains('npm-shrinkwrap.json') -and $detectedLockfiles.Contains('package-lock.json')) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.MULTIPLE_NPM_LOCKFILES' `
            -Category 'DEPENDENCY' -Severity 'WARNING' -Title 'npm-shrinkwrap.json 与 package-lock.json 同时存在' `
            -Explanation 'npm 会优先使用 shrinkwrap，另一份 lockfile 可能让人误判真实依赖基线。' `
            -SafeAction '确认项目发布策略后只保留有效基线。' `
            -Evidence @('MULTIPLE_NPM_LOCKFILES')
    }
    if ($detectedLockfiles.Count -eq 0 -and $directSpecs.Count -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.LOCKFILE_MISSING' `
            -Category 'DEPENDENCY' -Severity 'WARNING' -Title '项目有依赖但没有 lockfile' `
            -Explanation '没有 lockfile 时，不同时间安装可能得到不同版本。' `
            -SafeAction '先确认包管理器，再在获批的修改任务中生成 lockfile。' `
            -Evidence @('LOCKFILE_NOT_FOUND')
    }
    if (
        $declaredManagerName -notin @('UNSPECIFIED', 'UNKNOWN') -and
        $detectedManagers.Count -gt 0 -and
        $declaredManagerName -notin $detectedManagers
    ) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.DECLARED_MANAGER_MISMATCH' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title '声明的包管理器与 lockfile 不一致' `
            -Explanation 'packageManager 字段和现有 lockfile 指向不同的包管理器。' `
            -SafeAction '先核对团队约定，不要盲目删除 lockfile 或重装。' `
            -Evidence @('PACKAGE_MANAGER_LOCKFILE_MISMATCH')
    }

    $nodeTool = Get-MakerGuardToolRecord -HostProbe $HostProbe -Name 'node'
    if ($null -eq $nodeTool -or $nodeTool.status -ne 'FOUND') {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NODE_RUNTIME_UNAVAILABLE' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title 'Node 项目找不到可信的 Node 运行时' `
            -Explanation '项目是 Node 项目，但 Node 缺失或被项目内同名程序遮蔽。' `
            -SafeAction '先修复 Node 的安装或 PATH，不要改业务代码。' `
            -Evidence @('NODE_RUNTIME_NOT_TRUSTED')
    }
    elseif ($nodeTool.versionStatus -ne 'PASS' -or $null -eq $nodeTool.version) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NODE_VERSION_UNVERIFIED' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title '无法确认当前 Node 版本' `
            -Explanation 'Node 路径存在，但版本查询没有产生可验证的版本号。' `
            -SafeAction '先核对 Node 可执行文件身份，不要假设它满足项目要求。' `
            -Evidence @('NODE_VERSION_NOT_VERIFIED')
    }
    $effectiveManager = if ($declaredManagerName -notin @('UNSPECIFIED', 'UNKNOWN')) {
        $declaredManagerName
    }
    elseif ($detectedManagers.Count -eq 1) {
        $detectedManagers[0]
    }
    else {
        'UNDETERMINED'
    }
    $packageManagerVersionComparison = 'SKIP'
    if ($effectiveManager -eq 'npm') {
        $npmTool = Get-MakerGuardToolRecord -HostProbe $HostProbe -Name 'npm'
        if ($null -eq $npmTool -or $npmTool.status -ne 'FOUND') {
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NPM_UNAVAILABLE' `
                -Category 'DEPENDENCY' -Severity 'ERROR' -Title 'npm 项目找不到可信的 npm' `
                -Explanation '项目声明或 lockfile 表明它使用 npm，但 npm.cmd 未找到或被遮蔽。' `
                -SafeAction '先修复 Node/npm 安装和 PATH。' `
                -Evidence @('NPM_NOT_TRUSTED')
        }
        elseif ($npmTool.versionStatus -ne 'PASS' -or $null -eq $npmTool.version) {
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NPM_VERSION_UNVERIFIED' `
                -Category 'DEPENDENCY' -Severity 'ERROR' -Title '无法确认当前 npm 版本' `
                -Explanation 'npm.cmd 路径存在，但未能从可信元数据读出 npm 版本。' `
                -SafeAction '先核对 Node/npm 安装完整性，不要盲目重生 lockfile。' `
                -Evidence @('NPM_VERSION_NOT_VERIFIED')
        }
        elseif (
            $declaredManagerName -eq 'npm' -and
            $null -ne $declaredManagerVersion -and
            $null -ne $npmTool.version
        ) {
            $declaredNpmMatch = [regex]::Match(
                [string]$declaredManagerVersion,
                '^([0-9]+\.[0-9]+\.[0-9]+)'
            )
            $actualNpmMatch = [regex]::Match(
                [string]$npmTool.version,
                '^([0-9]+\.[0-9]+\.[0-9]+)$'
            )
            if ($declaredNpmMatch.Success -and $actualNpmMatch.Success) {
                if ($declaredNpmMatch.Groups[1].Value -eq $actualNpmMatch.Groups[1].Value) {
                    $packageManagerVersionComparison = 'PASS'
                }
                else {
                    $packageManagerVersionComparison = 'FAIL'
                    Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NPM_VERSION_MISMATCH' `
                        -Category 'DEPENDENCY' -Severity 'ERROR' -Title '当前 npm 版本与 packageManager 声明不一致' `
                        -Explanation '项目明确锁定了 npm 版本，当前 PATH 中的 npm 不是该版本。' `
                        -SafeAction '先切换到项目锁定的 npm 版本，不要重生 lockfile 或修改业务代码。' `
                        -Evidence @('NPM_VERSION_PIN_FAILED')
                }
            }
        }
    }
    elseif ($effectiveManager -in @('pnpm', 'yarn', 'bun')) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.PACKAGE_MANAGER_VERSION_NOT_PROBED' `
            -Category 'DEPENDENCY' -Severity 'INFO' -Title '本小块未校验当前包管理器版本' `
            -Explanation ('已识别项目使用 {0}，但 D1 只实现了 npm 工具身份校验。' -f $effectiveManager) `
            -SafeAction '不要把“已找到 lockfile”误当成包管理器环境已验证。' `
            -Evidence @('PACKAGE_MANAGER_VERSION_NOT_CHECKED')
    }

    $engineObject = Get-MakerGuardJsonProperty -InputObject $packageJson -Name 'engines'
    $engineShapeValid = (
        $null -eq $engineObject -or
        $engineObject -is [System.Collections.IDictionary] -or
        $engineObject -is [System.Management.Automation.PSCustomObject]
    )
    if (-not $engineShapeValid) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.ENGINES_SHAPE_INVALID' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title 'engines 字段不是 JSON 对象' `
            -Explanation 'package.json 的 engines 必须是“工具名: 版本范围”对象。' `
            -SafeAction '先修复 package.json 结构，不要根据当前异常值切换 Node。' `
            -Evidence @('ENGINES_SECTION_NOT_OBJECT')
    }
    $nodeRangeValue = if ($engineShapeValid) {
        Get-MakerGuardJsonProperty -InputObject $engineObject -Name 'node'
    }
    else {
        $null
    }
    $nodeRangeDeclared = $null -ne $nodeRangeValue
    $nodeRangeValueValid = (
        $null -eq $nodeRangeValue -or
        ($nodeRangeValue -is [string] -and -not [string]::IsNullOrWhiteSpace([string]$nodeRangeValue))
    )
    if (-not $nodeRangeValueValid) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NODE_ENGINE_VALUE_INVALID' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title 'engines.node 不是非空字符串' `
            -Explanation '诊断器不会将对象、数组或空值猜成 Node 版本范围。' `
            -SafeAction '将 engines.node 修复为标准 semver 字符串后再诊断。' `
            -Evidence @('NODE_ENGINE_VALUE_NOT_STRING')
    }
    $rawNodeRange = if ($nodeRangeValueValid -and $null -ne $nodeRangeValue) {
        [string]$nodeRangeValue
    }
    else {
        ''
    }
    $nodeRange = if (
        $nodeRangeDeclared -and
        $rawNodeRange.Length -le 120 -and
        $rawNodeRange -match '^[0-9vVxX*.^~<>=|+\-.\s]+$'
    ) {
        $rawNodeRange
    }
    else {
        $null
    }
    if ($nodeRangeDeclared -and $nodeRangeValueValid -and $null -eq $nodeRange) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NODE_ENGINE_RANGE_REDACTED' `
            -Category 'DEPENDENCY' -Severity 'WARNING' -Title 'Node engines 字段不是安全的版本范围' `
            -Explanation '该字段包含非版本字符或过长，诊断报告不会原样回显。' `
            -SafeAction '检查 package.json 的 engines.node，将它改为标准 semver 范围后再诊断。' `
            -Evidence @('NODE_ENGINE_RANGE_NOT_SAFE_TO_ECHO')
    }
    $currentNodeVersion = $null
    $engineComparison = 'SKIP'
    if ($null -ne $nodeTool -and -not [string]::IsNullOrWhiteSpace([string]$nodeTool.version)) {
        $versionMatch = [regex]::Match([string]$nodeTool.version, '[vV]?(\d+\.\d+\.\d+(?:[+-][0-9A-Za-z.-]+)?)')
        if ($versionMatch.Success) {
            $currentNodeVersion = $versionMatch.Groups[1].Value
        }
    }
    if ($null -ne $nodeRange -and $null -ne $currentNodeVersion) {
        $engineResult = Test-MakerGuardVersionRange -ActualVersion $currentNodeVersion -Range $nodeRange
        if (-not $engineResult.comparable) {
            $engineComparison = 'SKIP'
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NODE_ENGINE_RANGE_UNSUPPORTED' `
                -Category 'DEPENDENCY' -Severity 'INFO' -Title 'Node engines 范围过于复杂' `
                -Explanation '诊断器不能保证正确解释这个版本范围，因此没有猜测结论。' `
                -SafeAction '使用包管理器的标准 semver 工具再核对。' `
                -Evidence @('SEMVER_RANGE_NOT_COMPARABLE')
        }
        elseif ($engineResult.satisfied) {
            $engineComparison = 'PASS'
        }
        else {
            $engineComparison = 'FAIL'
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NODE_ENGINE_MISMATCH' `
                -Category 'DEPENDENCY' -Severity 'ERROR' -Title '当前 Node 版本不符合项目 engines 要求' `
                -Explanation '已使用确定性版本比较确认不匹配。' `
                -SafeAction '先切换到项目要求的 Node 版本，不要修改业务代码。' `
                -Evidence @('NODE_ENGINE_RANGE_FAILED')
        }
    }

    $lockfileStatus = if ($detectedLockfiles.Count -eq 0) { 'NOT_FOUND' } else { 'PRESENT' }
    $rootSpecMismatchCount = 0
    $npmLockName = if ($detectedLockfiles.Contains('npm-shrinkwrap.json')) {
        'npm-shrinkwrap.json'
    }
    elseif ($detectedLockfiles.Contains('package-lock.json')) {
        'package-lock.json'
    }
    else {
        $null
    }
    if ($null -ne $npmLockName -and -not $directDependencyLimitExceeded) {
        try {
            $npmLock = Read-MakerGuardJsonFile -Path (Join-Path $ProjectRoot $npmLockName) `
                -AsHashtable -MaxBytes 67108864
            $packages = Get-MakerGuardJsonProperty -InputObject $npmLock -Name 'packages'
            $rootPackage = if ($null -eq $packages) {
                $null
            }
            else {
                Get-MakerGuardJsonProperty -InputObject $packages -Name ''
            }
            if ($null -eq $rootPackage) {
                $lockfileStatus = 'PARTIAL'
                Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NPM_LOCK_ROOT_UNAVAILABLE' `
                    -Category 'DEPENDENCY' -Severity 'INFO' -Title 'npm lockfile 没有可直接比对的根依赖记录' `
                    -Explanation '这可能是旧版 lockfile，本次不猜测 package.json 是否同步。' `
                    -SafeAction '使用项目约定的 npm 版本做进一步只读校验。' `
                    -Evidence @('LOCKFILE_ROOT_RECORD_UNAVAILABLE')
            }
            else {
                foreach ($groupName in $dependencyGroups.Keys) {
                    $expectedMap = $dependencyGroups[$groupName]
                    $lockedMap = Get-MakerGuardStringMap -InputObject $rootPackage -Name $groupName
                    $allNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
                    foreach ($name in $expectedMap.Keys) { [void]$allNames.Add($name) }
                    foreach ($name in $lockedMap.Keys) { [void]$allNames.Add($name) }
                    foreach ($name in $allNames) {
                        if (
                            -not $expectedMap.Contains($name) -or
                            -not $lockedMap.Contains($name) -or
                            $expectedMap[$name] -cne $lockedMap[$name]
                        ) {
                            $rootSpecMismatchCount++
                        }
                    }
                }
                if ($rootSpecMismatchCount -gt 0) {
                    $lockfileStatus = 'MISMATCH'
                    Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.LOCKFILE_SPEC_MISMATCH' `
                        -Category 'DEPENDENCY' -Severity 'ERROR' -Title 'package.json 与 npm lockfile 不一致' `
                        -Explanation ('根依赖声明有 {0} 处不一致。' -f $rootSpecMismatchCount) `
                        -SafeAction '先确认哪份是正确基线，再在获批任务中更新 lockfile。' `
                        -Evidence @('ROOT_DEPENDENCY_SPEC_MISMATCH')
                }
                else {
                    $lockfileStatus = 'VALID'
                }
            }
        }
        catch {
            $lockfileStatus = 'INVALID'
            $lockfileTooLarge = $_.Exception.Message -eq 'JSON_FILE_TOO_LARGE'
            $lockfileIsReparsePoint = $_.Exception.Message -eq 'JSON_FILE_REPARSE_POINT'
            Add-MakerGuardFinding -Findings $findings `
                -Code $(if ($lockfileTooLarge) {
                    'DEPENDENCY.NPM_LOCK_TOO_LARGE'
                } elseif ($lockfileIsReparsePoint) {
                    'DEPENDENCY.NPM_LOCK_REPARSE_REFUSED'
                } else {
                    'DEPENDENCY.NPM_LOCK_INVALID'
                }) `
                -Category 'DEPENDENCY' -Severity 'ERROR' `
                -Title $(if ($lockfileTooLarge) {
                    'npm lockfile 超过诊断上限'
                } elseif ($lockfileIsReparsePoint) {
                    'npm lockfile 是符号链接或重解析点'
                } else {
                    'npm lockfile 无法解析'
                }) `
                -Explanation $(if ($lockfileTooLarge) {
                    'lockfile 超过 64 MiB，本次未将它整体载入内存。'
                } elseif ($lockfileIsReparsePoint) {
                    '为避免越界读取项目外文件，本次没有跟随该链接。'
                } else {
                    '当前 lockfile 不是严格 UTF-8 JSON，或 JSON 已损坏。'
                }) `
                -SafeAction '先查明 lockfile 变更来源，不要盲目删除后重装。' `
                -Evidence @($(if ($lockfileTooLarge) {
                    'NPM_LOCK_SIZE_LIMIT_EXCEEDED'
                } elseif ($lockfileIsReparsePoint) {
                    'NPM_LOCK_REPARSE_POINT'
                } else {
                    'NPM_LOCK_PARSE_FAILED'
                }))
        }
    }
    elseif ($null -ne $npmLockName -and $directDependencyLimitExceeded) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NPM_LOCK_DETAIL_SKIPPED' `
            -Category 'DEPENDENCY' -Severity 'INFO' -Title '跳过 npm lockfile 根依赖逐项比对' `
            -Explanation '直接依赖数量已超过 D1 预算，因此本次只记录 lockfile 存在。' `
            -SafeAction '先检查 package.json 的依赖声明是否异常。' `
            -Evidence @('LOCKFILE_DETAIL_SKIPPED_BY_BUDGET')
    }
    elseif ($detectedLockfiles.Count -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.LOCKFILE_CONTENT_NOT_PROBED' `
            -Category 'DEPENDENCY' -Severity 'INFO' -Title '本小块未解析该 lockfile 内容' `
            -Explanation 'D1 只对 npm JSON lockfile 做根依赖一致性比对，其他 lockfile 本次只确认存在。' `
            -SafeAction '使用对应包管理器的后续只读校验，不要直接重生 lockfile。' `
            -Evidence @('LOCKFILE_CONTENT_NOT_CHECKED')
    }

    $nodeModulesPath = Join-Path $ProjectRoot 'node_modules'
    $nodeModulesPresent = Test-Path -LiteralPath $nodeModulesPath -PathType Container
    $metadataCheckedCount = 0
    $missingCount = 0
    $optionalMissingCount = 0
    $invalidMetadataCount = 0
    $versionMismatchCount = 0
    $rangeSkippedCount = 0
    $reparseSkippedCount = 0
    $nodeModulesIsReparsePoint = $false
    if ($nodeModulesPresent) {
        $nodeModulesInfo = Get-Item -LiteralPath $nodeModulesPath -Force
        $nodeModulesIsReparsePoint = (
            ($nodeModulesInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
        )
    }
    if ($directDependencyLimitExceeded) {
        $rangeSkippedCount = $directSpecs.Count
    }
    elseif ($directSpecs.Count -gt 0 -and -not $nodeModulesPresent) {
        $missingCount = $requiredDirectCount
        $optionalMissingCount = $directSpecs.Count - $requiredDirectCount
    }
    if ($missingCount -gt 0 -and -not $nodeModulesPresent) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.NODE_MODULES_MISSING' `
            -Category 'DEPENDENCY' -Severity 'ERROR' -Title 'node_modules 缺失' `
            -Explanation ('项目声明了 {0} 个必需直接依赖，但未找到 node_modules。' -f $requiredDirectCount) `
            -SafeAction '先确认 lockfile 和包管理器，再单独获批安装；本诊断不会自动安装。' `
            -Evidence @('NODE_MODULES_NOT_FOUND')
    }
    elseif ($nodeModulesPresent -and $nodeModulesIsReparsePoint -and -not $directDependencyLimitExceeded) {
        $reparseSkippedCount = $directSpecs.Count
    }
    elseif ($nodeModulesPresent -and -not $directDependencyLimitExceeded) {
        foreach ($dependencyName in $directSpecs.Keys) {
            if ($dependencyName -notmatch '^(?:@[A-Za-z0-9][A-Za-z0-9._-]*/)?[A-Za-z0-9][A-Za-z0-9._-]*$') {
                $rangeSkippedCount++
                continue
            }
            $segments = @($dependencyName -split '/')
            $dependencyDirectory = $nodeModulesPath
            $dependencyMissing = $false
            $dependencyHasReparsePoint = $false
            foreach ($segment in $segments) {
                $dependencyDirectory = [System.IO.Path]::GetFullPath(
                    (Join-Path $dependencyDirectory $segment)
                )
                if (-not (Test-MakerGuardPathWithin -Root $nodeModulesPath -Candidate $dependencyDirectory)) {
                    $rangeSkippedCount++
                    $dependencyMissing = $true
                    break
                }
                if (-not (Test-Path -LiteralPath $dependencyDirectory -PathType Container)) {
                    if ($optionalDependencyNames.Contains([string]$dependencyName)) {
                        $optionalMissingCount++
                    }
                    else {
                        $missingCount++
                    }
                    $dependencyMissing = $true
                    break
                }
                $directoryInfo = Get-Item -LiteralPath $dependencyDirectory -Force
                if (($directoryInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $reparseSkippedCount++
                    $dependencyHasReparsePoint = $true
                    break
                }
            }
            if ($dependencyMissing -or $dependencyHasReparsePoint) {
                continue
            }
            if (-not (Test-MakerGuardPathWithin -Root $nodeModulesPath -Candidate $dependencyDirectory)) {
                $rangeSkippedCount++
                continue
            }
            $installedManifestPath = Join-Path $dependencyDirectory 'package.json'
            if (-not (Test-Path -LiteralPath $installedManifestPath -PathType Leaf)) {
                $invalidMetadataCount++
                continue
            }
            try {
                $installedManifest = Read-MakerGuardJsonFile -Path $installedManifestPath
                $installedVersion = [string](Get-MakerGuardJsonProperty -InputObject $installedManifest -Name 'version')
                if ([string]::IsNullOrWhiteSpace($installedVersion)) {
                    $invalidMetadataCount++
                    continue
                }
                $metadataCheckedCount++
                $rangeResult = Test-MakerGuardVersionRange -ActualVersion $installedVersion `
                    -Range ([string]$directSpecs[$dependencyName])
                if (-not $rangeResult.comparable) {
                    $rangeSkippedCount++
                }
                elseif (-not $rangeResult.satisfied) {
                    $versionMismatchCount++
                }
            }
            catch {
                $invalidMetadataCount++
            }
        }
        if ($missingCount -gt 0) {
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.DIRECT_DEPENDENCY_MISSING' `
                -Category 'DEPENDENCY' -Severity 'ERROR' -Title '有直接依赖没有安装完整' `
                -Explanation ('在 node_modules 中未找到 {0} 个已声明的直接依赖。' -f $missingCount) `
                -SafeAction '先核对 lockfile，再在获批的安装步骤中恢复依赖。' `
                -Evidence @('DIRECT_DEPENDENCY_DIRECTORY_MISSING')
        }
        if ($invalidMetadataCount -gt 0) {
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.INSTALLED_METADATA_INVALID' `
                -Category 'DEPENDENCY' -Severity 'ERROR' -Title '已安装依赖的版本信息不完整' `
                -Explanation ('{0} 个直接依赖缺少可解析的 package.json/version。' -f $invalidMetadataCount) `
                -SafeAction '将它视为依赖目录不完整，不要修改业务代码。' `
                -Evidence @('INSTALLED_PACKAGE_METADATA_INVALID')
        }
        if ($versionMismatchCount -gt 0) {
            Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.INSTALLED_VERSION_MISMATCH' `
                -Category 'DEPENDENCY' -Severity 'ERROR' -Title '已安装版本不符合 package.json' `
                -Explanation ('确认有 {0} 个直接依赖不满足声明的版本范围。' -f $versionMismatchCount) `
                -SafeAction '先确认 lockfile 基线，再进行获批的依赖恢复。' `
                -Evidence @('INSTALLED_VERSION_RANGE_FAILED')
        }
    }
    if ($reparseSkippedCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.REPARSE_METADATA_SKIPPED' `
            -Category 'DEPENDENCY' -Severity 'INFO' -Title '跳过了重解析点依赖' `
            -Explanation ('{0} 个直接依赖位于链接或 junction 路径，为避免越界读取，本次没有跟随。' -f $reparseSkippedCount) `
            -SafeAction '如果项目使用 pnpm，后续应使用专用的 pnpm 只读校验。' `
            -Evidence @('REPARSE_POINT_NOT_FOLLOWED')
    }
    if ($optionalMissingCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.OPTIONAL_DEPENDENCY_MISSING' `
            -Category 'DEPENDENCY' -Severity 'INFO' -Title '有可选依赖未安装' `
            -Explanation ('{0} 个 optionalDependencies 项未安装；这可能是正常的平台差异，本次不按必需依赖故障处理。' -f `
                $optionalMissingCount) `
            -SafeAction '只有在项目功能明确依赖它时，才做进一步平台验证。' `
            -Evidence @('OPTIONAL_DEPENDENCY_NOT_INSTALLED')
    }
    if ($rangeSkippedCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'DEPENDENCY.VERSION_RANGE_COMPARISON_SKIPPED' `
            -Category 'DEPENDENCY' -Severity 'INFO' -Title '有依赖版本范围未做确定性比较' `
            -Explanation ('{0} 个直接依赖使用了 D1 未支持的版本语法，或因安全预算被跳过。' -f $rangeSkippedCount) `
            -SafeAction '不要把“未发现不匹配”理解为“已全部验证通过”。' `
            -Evidence @('VERSION_RANGE_COMPARISON_NOT_COMPLETE')
    }

    return [pscustomobject][ordered]@{
        dependencies = [pscustomobject][ordered]@{
            applicable = $true
            packageJsonStatus = 'VALID'
            declaredPackageManager = [pscustomobject][ordered]@{
                name = $declaredManagerName
                versionFingerprint = if ($null -eq $declaredManagerVersion) {
                    $null
                }
                else {
                    Get-MakerGuardSha256Text -Text ([string]$declaredManagerVersion)
                }
            }
            effectivePackageManager = $effectiveManager
            packageManagerVersionComparison = $packageManagerVersionComparison
            detectedLockfiles = @($detectedLockfiles)
            detectedManagers = @($detectedManagers)
            lockfileStatus = $lockfileStatus
            lockfileRootSpecMismatchCount = $rootSpecMismatchCount
            nodeModules = [pscustomobject][ordered]@{
                present = $nodeModulesPresent
                directDeclaredCount = $directSpecs.Count
                metadataCheckedCount = $metadataCheckedCount
                missingCount = $missingCount
                optionalMissingCount = $optionalMissingCount
                invalidMetadataCount = $invalidMetadataCount
                confirmedVersionMismatchCount = $versionMismatchCount
                rangeComparisonSkippedCount = $rangeSkippedCount
                reparsePointSkippedCount = $reparseSkippedCount
            }
            nodeEngine = [pscustomobject][ordered]@{
                declared = $nodeRangeDeclared
                rangeFingerprint = if ($nodeRangeDeclared -and $nodeRangeValue -is [string]) {
                    Get-MakerGuardSha256Text -Text ([string]$nodeRangeValue)
                }
                else {
                    $null
                }
                currentVersion = $currentNodeVersion
                comparison = $engineComparison
            }
        }
        findings = @($findings)
    }
}
