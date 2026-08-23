Set-StrictMode -Version Latest

function Add-MakerGuardFinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Findings,
        [Parameter(Mandatory)][string]$Code,
        [Parameter(Mandatory)][ValidateSet('HOST_ENV', 'DEPENDENCY', 'ENCODING', 'SHELL_SEMANTICS')][string]$Category,
        [Parameter(Mandatory)][ValidateSet('ERROR', 'WARNING', 'INFO')][string]$Severity,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Explanation,
        [Parameter(Mandatory)][string]$SafeAction,
        [string[]]$Evidence = @()
    )

    [void]$Findings.Add([pscustomobject][ordered]@{
        code = $Code
        category = $Category
        severity = $Severity
        title = $Title
        explanation = $Explanation
        safeAction = $SafeAction
        evidence = @($Evidence)
    })
}

function Get-MakerGuardSha256Text {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $hash = [System.Security.Cryptography.SHA256]::HashData($bytes)
    return [Convert]::ToHexString($hash).ToLowerInvariant()
}

function Get-MakerGuardNormalizedDirectoryPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $pathRoot = [System.IO.Path]::GetPathRoot($fullPath)
    if ($fullPath.Equals($pathRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $pathRoot
    }
    return $fullPath.TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    )
}

function Test-MakerGuardPathWithin {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Candidate
    )

    $rootPath = Get-MakerGuardNormalizedDirectoryPath -Path $Root
    $candidatePath = [System.IO.Path]::GetFullPath($Candidate)
    if ($candidatePath.Equals($rootPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }

    $rootPrefix = $rootPath + [System.IO.Path]::DirectorySeparatorChar
    return $candidatePath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
}

function ConvertTo-MakerGuardSafePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$ProjectRoot
    )

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fileName = [System.IO.Path]::GetFileName($fullPath)
    if (Test-MakerGuardPathWithin -Root $ProjectRoot -Candidate $fullPath) {
        $relative = [System.IO.Path]::GetRelativePath($ProjectRoot, $fullPath)
        if ($relative -eq '.') {
            return '<PROJECT>'
        }
        return '<PROJECT>\...\{0}' -f $fileName
    }

    $knownRoots = @(
        [pscustomobject]@{ Value = $env:USERPROFILE; Token = '%USERPROFILE%' }
        [pscustomobject]@{ Value = $env:ProgramFiles; Token = '%PROGRAMFILES%' }
        [pscustomobject]@{ Value = ${env:ProgramFiles(x86)}; Token = '%PROGRAMFILES(X86)%' }
        [pscustomobject]@{ Value = $env:WINDIR; Token = '%WINDIR%' }
    )

    foreach ($knownRoot in $knownRoots) {
        if ([string]::IsNullOrWhiteSpace([string]$knownRoot.Value)) {
            continue
        }
        if (Test-MakerGuardPathWithin -Root $knownRoot.Value -Candidate $fullPath) {
            $relative = [System.IO.Path]::GetRelativePath($knownRoot.Value, $fullPath)
            if ($relative -eq '.') {
                return $knownRoot.Token
            }
            return '{0}\...\{1}' -f $knownRoot.Token, $fileName
        }
    }

    return '<OTHER>\{0}' -f $fileName
}

function Get-MakerGuardCommandCandidates {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$CommandNames)

    $paths = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )

    foreach ($commandName in $CommandNames) {
        $commands = @(Get-Command -Name $commandName -All -ErrorAction SilentlyContinue)
        foreach ($command in $commands) {
            $source = [string]$command.Source
            if ([string]::IsNullOrWhiteSpace($source)) {
                continue
            }
            try {
                $fullPath = [System.IO.Path]::GetFullPath($source)
            }
            catch {
                continue
            }
            if ($seen.Add($fullPath)) {
                [void]$paths.Add($fullPath)
            }
        }
    }

    return @($paths)
}

function Invoke-MakerGuardVersionProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string[]]$Arguments,
        [ValidateSet('UTF8', 'UNICODE')][string]$OutputEncoding = 'UTF8',
        [ValidateRange(500, 10000)][int]$TimeoutMilliseconds = 4000
    )

    $process = $null
    try {
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $Executable
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $allowedEnvironmentNames = @(
            'SystemRoot',
            'WINDIR',
            'ComSpec',
            'TEMP',
            'TMP',
            'PATH',
            'PATHEXT',
            'USERPROFILE',
            'LOCALAPPDATA',
            'APPDATA',
            'ProgramData',
            'ProgramFiles',
            'ProgramFiles(x86)',
            'PROCESSOR_ARCHITECTURE',
            'NUMBER_OF_PROCESSORS'
        )
        $startInfo.Environment.Clear()
        foreach ($environmentName in $allowedEnvironmentNames) {
            $environmentValue = [System.Environment]::GetEnvironmentVariable(
                $environmentName,
                [System.EnvironmentVariableTarget]::Process
            )
            if ($null -ne $environmentValue) {
                $startInfo.Environment[$environmentName] = $environmentValue
            }
        }
        if ($OutputEncoding -eq 'UNICODE') {
            $startInfo.StandardOutputEncoding = [System.Text.Encoding]::Unicode
            $startInfo.StandardErrorEncoding = [System.Text.Encoding]::Unicode
        }
        else {
            $startInfo.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
            $startInfo.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
        }
        foreach ($argument in $Arguments) {
            [void]$startInfo.ArgumentList.Add($argument)
        }

        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'PROCESS_START_RETURNED_FALSE'
        }

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            try {
                $process.Kill($true)
            }
            catch {
            }
            return [pscustomobject][ordered]@{
                status = 'FAIL'
                exitCode = $null
                version = $null
                outputHash = $null
                errorCode = 'VERSION_PROBE_TIMEOUT'
            }
        }

        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $combined = ($stdout + [System.Environment]::NewLine + $stderr).Trim()
        $firstLine = @(
            $combined -split '\r?\n' |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_.Length -gt 0 }
        ) | Select-Object -First 1
        if ($null -ne $firstLine) {
            $firstLine = [regex]::Replace(
                [string]$firstLine,
                '[\u0000-\u0008\u000B\u000C\u000E-\u001F]',
                ''
            )
            if ($firstLine.Length -gt 160) {
                $firstLine = $firstLine.Substring(0, 160)
            }
        }

        return [pscustomobject][ordered]@{
            status = if ($process.ExitCode -eq 0) { 'PASS' } else { 'FAIL' }
            exitCode = $process.ExitCode
            version = if ($null -eq $firstLine) { $null } else { [string]$firstLine }
            outputHash = Get-MakerGuardSha256Text -Text $combined
            errorCode = if ($process.ExitCode -eq 0) { $null } else { 'VERSION_PROBE_NONZERO' }
        }
    }
    catch {
        return [pscustomobject][ordered]@{
            status = 'FAIL'
            exitCode = $null
            version = $null
            outputHash = $null
            errorCode = 'VERSION_PROBE_START_FAILED'
        }
    }
    finally {
        if ($null -ne $process) {
            $process.Dispose()
        }
    }
}

function Get-MakerGuardNpmVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$NpmCommandPath)

    try {
        $npmRoot = Split-Path -Parent $NpmCommandPath
        $manifestPath = Join-Path $npmRoot 'node_modules\npm\package.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            return $null
        }
        if ((Get-Item -LiteralPath $manifestPath -Force).Length -gt 1048576) {
            return $null
        }
        $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
        $manifestText = [System.IO.File]::ReadAllText($manifestPath, $strictUtf8)
        $manifest = $manifestText | ConvertFrom-Json -Depth 10
        $versionProperty = $manifest.PSObject.Properties['version']
        if ($null -eq $versionProperty -or [string]::IsNullOrWhiteSpace([string]$versionProperty.Value)) {
            return $null
        }
        $version = [string]$versionProperty.Value
        if ($version -notmatch '^[0-9][0-9A-Za-z.+_-]{0,79}$') {
            return $null
        }
        return $version
    }
    catch {
        return $null
    }
}

function Get-MakerGuardSafeVersionToken {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ToolName,
        [Parameter(Mandatory)][string]$Output
    )

    $patterns = @{
        git = '(?i)\bgit\s+version\s+([0-9][0-9A-Za-z.+_-]{0,79})'
        node = '(?i)\bv?([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?)\b'
        npm = '^([0-9][0-9A-Za-z.+_-]{0,79})$'
        python = '(?i)\bpython\s+([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?)\b'
        java = '(?i)\bversion\s+["'']?([0-9]+(?:\.[0-9]+){1,3}(?:[-+][0-9A-Za-z.-]+)?)'
        docker = '(?i)\bdocker\s+version\s+([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?)'
        wsl = '([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)'
    }
    if (-not $patterns.ContainsKey($ToolName)) {
        return $null
    }
    $match = [regex]::Match($Output, $patterns[$ToolName])
    if (-not $match.Success) {
        return $null
    }
    return $match.Groups[1].Value
}

function Get-MakerGuardHostProbe {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProjectRoot)

    $findings = [System.Collections.Generic.List[object]]::new()
    $hostIsWindows = [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform(
        [System.Runtime.InteropServices.OSPlatform]::Windows
    )
    $isSupportedPowerShell = (
        $hostIsWindows -and
        $PSVersionTable.PSEdition -eq 'Core' -and
        $PSVersionTable.PSVersion.Major -ge 7
    )

    if (-not $hostIsWindows) {
        Add-MakerGuardFinding -Findings $findings -Code 'HOST.UNSUPPORTED_PLATFORM' `
            -Category 'HOST_ENV' -Severity 'ERROR' -Title '当前不是 Windows' `
            -Explanation '这一版只支持 Windows 10/11。' `
            -SafeAction '请改用 Windows 环境，或等待后续平台支持。' `
            -Evidence @('OS_PLATFORM_UNSUPPORTED')
    }
    if (-not $isSupportedPowerShell) {
        Add-MakerGuardFinding -Findings $findings -Code 'HOST.POWERSHELL_UNSUPPORTED' `
            -Category 'HOST_ENV' -Severity 'ERROR' -Title 'PowerShell 版本不符合要求' `
            -Explanation '这一版必须在 PowerShell 7 或更高版本中运行。' `
            -SafeAction '使用 pwsh.exe 重新运行诊断。' `
            -Evidence @('POWERSHELL_VERSION_UNSUPPORTED')
    }

    $toolDefinitions = @(
        [pscustomobject]@{ Name = 'git'; Commands = @('git.exe'); Arguments = @('--version'); Optional = $false; VersionSource = 'PROCESS'; OutputEncoding = 'UTF8' }
        [pscustomobject]@{ Name = 'node'; Commands = @('node.exe'); Arguments = @('--version'); Optional = $false; VersionSource = 'PROCESS'; OutputEncoding = 'UTF8' }
        [pscustomobject]@{ Name = 'npm'; Commands = @('npm.cmd'); Arguments = @(); Optional = $false; VersionSource = 'NPM_MANIFEST'; OutputEncoding = 'UTF8' }
        [pscustomobject]@{ Name = 'python'; Commands = @('python.exe', 'py.exe'); Arguments = @('--version'); Optional = $true; VersionSource = 'PROCESS'; OutputEncoding = 'UTF8' }
        [pscustomobject]@{ Name = 'java'; Commands = @('java.exe'); Arguments = @('-version'); Optional = $true; VersionSource = 'PROCESS'; OutputEncoding = 'UTF8' }
        [pscustomobject]@{ Name = 'docker'; Commands = @('docker.exe'); Arguments = @('--version'); Optional = $true; VersionSource = 'PROCESS'; OutputEncoding = 'UTF8' }
        [pscustomobject]@{ Name = 'wsl'; Commands = @('wsl.exe'); Arguments = @('--version'); Optional = $true; VersionSource = 'PROCESS'; OutputEncoding = 'UNICODE' }
    )

    $tools = [System.Collections.Generic.List[object]]::new()
    foreach ($definition in $toolDefinitions) {
        $candidates = @(Get-MakerGuardCommandCandidates -CommandNames $definition.Commands)
        if ($candidates.Count -eq 0) {
            [void]$tools.Add([pscustomobject][ordered]@{
                name = $definition.Name
                status = 'MISSING'
                candidateCount = 0
                selectedPath = $null
                selectedPathHash = $null
                versionStatus = 'SKIP'
                version = $null
                versionOutputHash = $null
                versionExitCode = $null
            })
            Add-MakerGuardFinding -Findings $findings -Code ('HOST.{0}_MISSING' -f $definition.Name.ToUpperInvariant()) `
                -Category 'HOST_ENV' -Severity $(if ($definition.Optional) { 'INFO' } else { 'WARNING' }) `
                -Title ('未找到 {0}' -f $definition.Name) `
                -Explanation $(if ($definition.Optional) {
                    '当前项目未必需要它，仅记录为可选工具缺失。'
                } else {
                    '当前 PATH 中没有找到这个常用工具。'
                }) `
                -SafeAction '先确认项目是否需要该工具，不要直接重装。' `
                -Evidence @('TOOL_NOT_RESOLVED')
            continue
        }

        $selectedPath = $candidates[0]
        $insideProject = Test-MakerGuardPathWithin -Root $ProjectRoot -Candidate $selectedPath
        if ($candidates.Count -gt 1) {
            Add-MakerGuardFinding -Findings $findings -Code ('HOST.{0}_MULTIPLE' -f $definition.Name.ToUpperInvariant()) `
                -Category 'HOST_ENV' -Severity 'WARNING' -Title ('{0} 存在多个候选路径' -f $definition.Name) `
                -Explanation ('PATH 中找到 {0} 个候选，实际使用哪个取决于排序。' -f $candidates.Count) `
                -SafeAction '确认首个解析路径是你期望的安装。' `
                -Evidence @('MULTIPLE_TOOL_RESOLUTIONS')
        }
        if ($insideProject) {
            Add-MakerGuardFinding -Findings $findings -Code ('HOST.{0}_PROJECT_SHADOW' -f $definition.Name.ToUpperInvariant()) `
                -Category 'HOST_ENV' -Severity 'ERROR' -Title ('项目目录里的 {0} 遮蔽了系统工具' -f $definition.Name) `
                -Explanation '当前命令解析到被检查项目内，诊断器不会执行它。' `
                -SafeAction '先检查 PATH 和项目内同名文件，不要运行该候选。' `
                -Evidence @('TOOL_RESOLVED_INSIDE_PROJECT')
        }

        $versionResult = [pscustomobject][ordered]@{
            status = 'SKIP'
            exitCode = $null
            version = $null
            outputHash = $null
            errorCode = if ($insideProject) { 'PROJECT_TOOL_NOT_EXECUTED' } else { $null }
        }
        if (-not $insideProject) {
            if ($definition.VersionSource -eq 'NPM_MANIFEST') {
                $npmVersion = Get-MakerGuardNpmVersion -NpmCommandPath $selectedPath
                $versionResult = [pscustomobject][ordered]@{
                    status = if ($null -eq $npmVersion) { 'SKIP' } else { 'PASS' }
                    exitCode = $null
                    version = $npmVersion
                    outputHash = if ($null -eq $npmVersion) { $null } else { Get-MakerGuardSha256Text -Text $npmVersion }
                    errorCode = if ($null -eq $npmVersion) { 'NPM_VERSION_METADATA_UNAVAILABLE' } else { $null }
                }
            }
            else {
                $versionResult = Invoke-MakerGuardVersionProbe -Executable $selectedPath `
                    -Arguments $definition.Arguments -OutputEncoding $definition.OutputEncoding
            }
        }

        if ($versionResult.status -eq 'PASS' -and $null -ne $versionResult.version) {
            $safeVersion = Get-MakerGuardSafeVersionToken -ToolName $definition.Name `
                -Output ([string]$versionResult.version)
            if ($null -eq $safeVersion) {
                $versionResult.status = 'SKIP'
                $versionResult.version = $null
                $versionResult.errorCode = 'VERSION_OUTPUT_UNRECOGNIZED'
            }
            else {
                $versionResult.version = $safeVersion
            }
        }

        if ($versionResult.status -eq 'FAIL') {
            Add-MakerGuardFinding -Findings $findings -Code ('HOST.{0}_VERSION_FAILED' -f $definition.Name.ToUpperInvariant()) `
                -Category 'HOST_ENV' -Severity 'WARNING' -Title ('无法读取 {0} 版本' -f $definition.Name) `
                -Explanation '工具路径已找到，但受控的版本查询失败或超时。' `
                -SafeAction '手动核对该工具路径，不要因此修改业务代码。' `
                -Evidence @([string]$versionResult.errorCode)
        }
        elseif (
            $versionResult.status -eq 'SKIP' -and
            -not $insideProject -and
            $null -ne $versionResult.errorCode
        ) {
            Add-MakerGuardFinding -Findings $findings -Code ('HOST.{0}_VERSION_UNAVAILABLE' -f $definition.Name.ToUpperInvariant()) `
                -Category 'HOST_ENV' -Severity $(if ($definition.Optional) { 'INFO' } else { 'WARNING' }) `
                -Title ('未确认 {0} 版本' -f $definition.Name) `
                -Explanation '路径已找到，但版本输出不符合该工具的安全版本格式，因此未原样回显。' `
                -SafeAction '手动核对工具身份和版本，不要因此修改业务代码。' `
                -Evidence @([string]$versionResult.errorCode)
        }

        [void]$tools.Add([pscustomobject][ordered]@{
            name = $definition.Name
            status = if ($insideProject) { 'PROJECT_SHADOWED' } else { 'FOUND' }
            candidateCount = $candidates.Count
            selectedPath = ConvertTo-MakerGuardSafePath -Path $selectedPath -ProjectRoot $ProjectRoot
            selectedPathHash = Get-MakerGuardSha256Text -Text $selectedPath.ToLowerInvariant()
            versionStatus = $versionResult.status
            version = $versionResult.version
            versionOutputHash = $versionResult.outputHash
            versionExitCode = $versionResult.exitCode
        })
    }

    return [pscustomobject][ordered]@{
        host = [pscustomobject][ordered]@{
            platform = if ($hostIsWindows) { 'WINDOWS' } else { 'OTHER' }
            osVersion = [System.Environment]::OSVersion.Version.ToString()
            architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToUpperInvariant()
            powershell = [pscustomobject][ordered]@{
                edition = [string]$PSVersionTable.PSEdition
                version = $PSVersionTable.PSVersion.ToString()
                supported = $isSupportedPowerShell
            }
            tools = @($tools)
        }
        findings = @($findings)
    }
}
