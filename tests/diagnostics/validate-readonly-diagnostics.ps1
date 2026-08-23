[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$diagnosticScript = Join-Path $projectRoot 'skills\ship-ai-project-safely\scripts\invoke-diagnostics.ps1'
$hostScript = Join-Path $projectRoot 'skills\ship-ai-project-safely\scripts\probe-host.ps1'
$dependencyScript = Join-Path $projectRoot 'skills\ship-ai-project-safely\scripts\check-dependencies.ps1'
$reportSchema = Join-Path $projectRoot 'skills\ship-ai-project-safely\assets\diagnostic-report.schema.json'
$pwshCommand = (Get-Command pwsh.exe -ErrorAction Stop).Source
$strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
$failures = [System.Collections.Generic.List[string]]::new()

function Assert-DiagnosticTest {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if (-not $Condition) {
        [void]$script:failures.Add($Message)
    }
}

function Write-TestJson {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][object]$Value
    )
    $json = $Value | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($Path, $json, $script:strictUtf8)
}

function Write-TestText {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )
    [System.IO.File]::WriteAllText($Path, $Value, $script:strictUtf8)
}

function Copy-TestJsonValue {
    param([Parameter(Mandatory)][object]$Value)

    return ($Value | ConvertTo-Json -Depth 40 -Compress | ConvertFrom-Json -Depth 40)
}

function Get-TestSnapshot {
    param([Parameter(Mandatory)][string]$Root)

    $snapshot = [ordered]@{}
    foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File -Force) {
        $relative = [System.IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\', '/')
        $snapshot[$relative] = [pscustomobject]@{
            length = $file.Length
            hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
    }
    return ,$snapshot
}

function Test-SnapshotsEqual {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Before,
        [Parameter(Mandatory)][System.Collections.IDictionary]$After
    )

    if ($Before.Count -ne $After.Count) {
        return $false
    }
    foreach ($key in $Before.Keys) {
        if (-not $After.Contains($key)) {
            return $false
        }
        if ($Before[$key].length -ne $After[$key].length -or $Before[$key].hash -ne $After[$key].hash) {
            return $false
        }
    }
    return $true
}

function Invoke-DiagnosticProcess {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][ValidateSet('Text', 'Json')][string]$OutputFormat,
        [string]$PathPrefix
    )

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $script:pwshCommand
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $startInfo.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    if (-not [string]::IsNullOrWhiteSpace($PathPrefix)) {
        $startInfo.Environment['PATH'] = $PathPrefix + [System.IO.Path]::PathSeparator + $env:PATH
    }
    foreach ($argument in @(
        '-NoLogo',
        '-NoProfile',
        '-File',
        $script:diagnosticScript,
        '-ProjectPath',
        $TargetPath,
        '-Format',
        $OutputFormat
    )) {
        [void]$startInfo.ArgumentList.Add($argument)
    }

    $process = [System.Diagnostics.Process]::new()
    try {
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'DIAGNOSTIC_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            try { $process.Kill($true) } catch { }
            throw 'DIAGNOSTIC_PROCESS_TIMEOUT'
        }
        return [pscustomobject]@{
            exitCode = $process.ExitCode
            stdout = $stdoutTask.GetAwaiter().GetResult()
            stderr = $stderrTask.GetAwaiter().GetResult()
        }
    }
    finally {
        $process.Dispose()
    }
}

function New-InstalledPackageFixture {
    param(
        [Parameter(Mandatory)][string]$NodeModulesRoot,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Version
    )

    $segments = @($Name -split '/')
    $packageDirectory = if ($segments.Count -eq 2) {
        Join-Path (Join-Path $NodeModulesRoot $segments[0]) $segments[1]
    }
    else {
        Join-Path $NodeModulesRoot $segments[0]
    }
    $null = New-Item -ItemType Directory -Path $packageDirectory -Force
    Write-TestJson -Path (Join-Path $packageDirectory 'package.json') -Value ([ordered]@{
        name = $Name
        version = $Version
    })
}

. $hostScript
. $dependencyScript

$currentDriveRoot = [System.IO.Path]::GetPathRoot($projectRoot)
Assert-DiagnosticTest -Condition (
    (Get-MakerGuardNormalizedDirectoryPath -Path $currentDriveRoot) -eq $currentDriveRoot
) -Message 'Drive-root normalization removed the root separator'

$semverCases = @(
    [pscustomobject]@{ Actual = '1.9.0'; Range = '^1.2.3'; Comparable = $true; Satisfied = $true }
    [pscustomobject]@{ Actual = '2.0.0'; Range = '^1.2.3'; Comparable = $true; Satisfied = $false }
    [pscustomobject]@{ Actual = '0.2.9'; Range = '^0.2.3'; Comparable = $true; Satisfied = $true }
    [pscustomobject]@{ Actual = '0.3.0'; Range = '^0.2.3'; Comparable = $true; Satisfied = $false }
    [pscustomobject]@{ Actual = '0.0.9'; Range = '^0.0'; Comparable = $true; Satisfied = $true }
    [pscustomobject]@{ Actual = '0.1.0'; Range = '^0.0'; Comparable = $true; Satisfied = $false }
    [pscustomobject]@{ Actual = '24.16.0'; Range = '>=20 <26'; Comparable = $true; Satisfied = $true }
    [pscustomobject]@{ Actual = '3.2.9'; Range = '~3.2.4'; Comparable = $true; Satisfied = $true }
    [pscustomobject]@{ Actual = '3.3.0'; Range = '~3.2.4'; Comparable = $true; Satisfied = $false }
    [pscustomobject]@{ Actual = '1.0.0'; Range = 'workspace:*'; Comparable = $false; Satisfied = $false }
)
foreach ($case in $semverCases) {
    $actual = Test-MakerGuardVersionRange -ActualVersion $case.Actual -Range $case.Range
    Assert-DiagnosticTest -Condition (
        $actual.comparable -eq $case.Comparable -and $actual.satisfied -eq $case.Satisfied
    ) -Message ('Semver case failed: {0} against {1}' -f $case.Actual, $case.Range)
}
$versionProbeMarker = 'VERSION_OUTPUT_SECRET_91ac'
$safeVersionToken = Get-MakerGuardSafeVersionToken -ToolName 'node' `
    -Output ('node v20.11.1 {0}' -f $versionProbeMarker)
Assert-DiagnosticTest -Condition (
    $safeVersionToken -eq '20.11.1' -and -not $safeVersionToken.Contains($versionProbeMarker)
) -Message 'Tool version sanitizer returned raw version output'

$secretEnvironmentName = 'MAKERGUARD_TEST_SECRET_ENV_44C1'
$secretEnvironmentMarker = 'ENVIRONMENT_SECRET_MUST_NOT_PASS_44c1'
$previousSecretEnvironment = [System.Environment]::GetEnvironmentVariable(
    $secretEnvironmentName,
    [System.EnvironmentVariableTarget]::Process
)
try {
    [System.Environment]::SetEnvironmentVariable(
        $secretEnvironmentName,
        $secretEnvironmentMarker,
        [System.EnvironmentVariableTarget]::Process
    )
    $environmentProbeCommand = @'
if ($null -eq [System.Environment]::GetEnvironmentVariable('MAKERGUARD_TEST_SECRET_ENV_44C1')) {
    Write-Output 'ENV_NOT_PRESENT'
    exit 0
}
Write-Output 'ENV_WAS_INHERITED'
exit 9
'@
    $environmentProbe = Invoke-MakerGuardVersionProbe -Executable $pwshCommand `
        -Arguments @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', $environmentProbeCommand)
    Assert-DiagnosticTest -Condition (
        $environmentProbe.status -eq 'PASS' -and
        $environmentProbe.version -eq 'ENV_NOT_PRESENT'
    ) -Message 'Version subprocess inherited a non-allowlisted secret environment variable'
}
finally {
    [System.Environment]::SetEnvironmentVariable(
        $secretEnvironmentName,
        $previousSecretEnvironment,
        [System.EnvironmentVariableTarget]::Process
    )
}

$tempParent = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
)
$testRoot = Join-Path $tempParent ('makerguard-d1-test-{0}' -f [guid]::NewGuid().ToString('N'))
$goodProject = Join-Path $testRoot '正常-node-项目'
$brokenProject = Join-Path $testRoot 'broken-node-project'
$invalidProject = Join-Path $testRoot 'invalid-package-json'
$oversizedProject = Join-Path $testRoot 'oversized-package-json'
$taintedMetadataProject = Join-Path $testRoot 'tainted-package-metadata'
$dependencyLimitProject = Join-Path $testRoot 'dependency-limit-project'
$shadowedToolProject = Join-Path $testRoot 'shadowed-tool-project'
$reparseProject = Join-Path $testRoot 'reparse-node-project'
$outsideNodeModules = Join-Path $testRoot 'outside-node-modules'

try {
    $null = New-Item -ItemType Directory -Path `
        $goodProject, $brokenProject, $invalidProject, $oversizedProject, `
        $taintedMetadataProject, $dependencyLimitProject, $shadowedToolProject, `
        $reparseProject, $outsideNodeModules

    $goodPackage = [ordered]@{
        name = 'fixture-good'
        private = $true
        engines = [ordered]@{ node = '*' }
        dependencies = [ordered]@{ 'left-pad' = '^1.3.0' }
        devDependencies = [ordered]@{ 'test-tool' = '~3.2.4' }
        optionalDependencies = [ordered]@{ 'optional-native' = '^1.0.0' }
    }
    Write-TestJson -Path (Join-Path $goodProject 'package.json') -Value $goodPackage
    Write-TestJson -Path (Join-Path $goodProject 'package-lock.json') -Value ([ordered]@{
        name = 'fixture-good'
        lockfileVersion = 3
        packages = [ordered]@{
            '' = [ordered]@{
                dependencies = [ordered]@{ 'left-pad' = '^1.3.0' }
                devDependencies = [ordered]@{ 'test-tool' = '~3.2.4' }
                optionalDependencies = [ordered]@{ 'optional-native' = '^1.0.0' }
            }
        }
    })
    $goodNodeModules = Join-Path $goodProject 'node_modules'
    New-InstalledPackageFixture -NodeModulesRoot $goodNodeModules -Name 'left-pad' -Version '1.3.0'
    New-InstalledPackageFixture -NodeModulesRoot $goodNodeModules -Name 'test-tool' -Version '3.2.8'

    $secretMarker = 'MAKERGUARD_TEST_SECRET_DO_NOT_READ_7f21'
    $brokenPackage = [ordered]@{
        name = 'fixture-broken'
        private = $true
        packageManager = 'npm@0.0.0'
        engines = [ordered]@{ node = '<0.0.1' }
        dependencies = [ordered]@{
            alpha = '^1.0.0'
            beta = '^2.0.0'
        }
    }
    Write-TestJson -Path (Join-Path $brokenProject 'package.json') -Value $brokenPackage
    Write-TestJson -Path (Join-Path $brokenProject 'package-lock.json') -Value ([ordered]@{
        name = 'fixture-broken'
        lockfileVersion = 3
        packages = [ordered]@{
            '' = [ordered]@{
                dependencies = [ordered]@{
                    alpha = '^9.0.0'
                    beta = '^2.0.0'
                }
            }
        }
    })
    Write-TestText -Path (Join-Path $brokenProject 'yarn.lock') -Value '# fixture lockfile'
    Write-TestText -Path (Join-Path $brokenProject '.env') -Value ('API_TOKEN={0}' -f $secretMarker)
    New-InstalledPackageFixture -NodeModulesRoot (Join-Path $brokenProject 'node_modules') `
        -Name 'alpha' -Version '2.0.0'

    Write-TestText -Path (Join-Path $invalidProject 'package.json') -Value '{ invalid json'
    Write-TestText -Path (Join-Path $invalidProject '.env') -Value ('SECRET={0}' -f $secretMarker)
    Write-TestText -Path (Join-Path $oversizedProject 'package.json') `
        -Value ('a' * (2097152 + 1))
    $metadataSecretMarker = 'PACKAGE_METADATA_SECRET_33be'
    Write-TestJson -Path (Join-Path $taintedMetadataProject 'package.json') -Value ([ordered]@{
        name = 'fixture-tainted'
        private = $true
        packageManager = ('npm@{0}=value' -f $metadataSecretMarker)
        engines = [ordered]@{ node = $metadataSecretMarker }
        dependencies = @('not-an-object')
    })
    $manyDependencies = [ordered]@{}
    for ($dependencyIndex = 0; $dependencyIndex -lt 5001; $dependencyIndex++) {
        $manyDependencies[('fixture-package-{0:D4}' -f $dependencyIndex)] = '1.0.0'
    }
    Write-TestJson -Path (Join-Path $dependencyLimitProject 'package.json') -Value ([ordered]@{
        name = 'fixture-dependency-limit'
        private = $true
        dependencies = $manyDependencies
    })
    Write-TestJson -Path (Join-Path $shadowedToolProject 'package.json') -Value ([ordered]@{
        name = 'fixture-shadowed-tool'
        private = $true
    })
    $shadowMarker = 'PROJECT_NODE_EXE_MUST_NOT_EXECUTE_5da2'
    Write-TestText -Path (Join-Path $shadowedToolProject 'node.exe') -Value $shadowMarker

    Write-TestJson -Path (Join-Path $reparseProject 'package.json') -Value ([ordered]@{
        name = 'fixture-reparse'
        private = $true
        dependencies = [ordered]@{ 'linked-package' = '^1.0.0' }
    })
    Write-TestJson -Path (Join-Path $reparseProject 'package-lock.json') -Value ([ordered]@{
        name = 'fixture-reparse'
        lockfileVersion = 3
        packages = [ordered]@{
            '' = [ordered]@{ dependencies = [ordered]@{ 'linked-package' = '^1.0.0' } }
        }
    })
    $outsidePackageDirectory = Join-Path $outsideNodeModules 'linked-package'
    $null = New-Item -ItemType Directory -Path $outsidePackageDirectory
    $outsideManifestPath = Join-Path $outsidePackageDirectory 'package.json'
    Write-TestText -Path $outsideManifestPath -Value ('{{ invalid {0}' -f $secretMarker)
    $null = New-Item -ItemType Junction -Path (Join-Path $reparseProject 'node_modules') `
        -Target $outsideNodeModules
    $projectRootJunction = Join-Path $testRoot 'project-root-junction'
    $null = New-Item -ItemType Junction -Path $projectRootJunction -Target $goodProject

    $goodBefore = Get-TestSnapshot -Root $goodProject
    $brokenBefore = Get-TestSnapshot -Root $brokenProject
    $invalidBefore = Get-TestSnapshot -Root $invalidProject
    $oversizedBefore = Get-TestSnapshot -Root $oversizedProject
    $taintedMetadataBefore = Get-TestSnapshot -Root $taintedMetadataProject
    $dependencyLimitBefore = Get-TestSnapshot -Root $dependencyLimitProject
    $shadowedToolBefore = Get-TestSnapshot -Root $shadowedToolProject
    $reparsePackageBefore = (Get-FileHash -LiteralPath (Join-Path $reparseProject 'package.json') `
        -Algorithm SHA256).Hash
    $reparseLockBefore = (Get-FileHash -LiteralPath (Join-Path $reparseProject 'package-lock.json') `
        -Algorithm SHA256).Hash
    $outsideManifestBefore = (Get-FileHash -LiteralPath $outsideManifestPath -Algorithm SHA256).Hash

    $goodRun = Invoke-DiagnosticProcess -TargetPath $goodProject -OutputFormat 'Json'
    $brokenRun = Invoke-DiagnosticProcess -TargetPath $brokenProject -OutputFormat 'Json'
    $invalidRun = Invoke-DiagnosticProcess -TargetPath $invalidProject -OutputFormat 'Json'
    $oversizedRun = Invoke-DiagnosticProcess -TargetPath $oversizedProject -OutputFormat 'Json'
    $taintedMetadataRun = Invoke-DiagnosticProcess -TargetPath $taintedMetadataProject -OutputFormat 'Json'
    $dependencyLimitRun = Invoke-DiagnosticProcess -TargetPath $dependencyLimitProject -OutputFormat 'Json'
    $shadowedToolRun = Invoke-DiagnosticProcess -TargetPath $shadowedToolProject -OutputFormat 'Json' `
        -PathPrefix $shadowedToolProject
    $reparseRun = Invoke-DiagnosticProcess -TargetPath $reparseProject -OutputFormat 'Json'
    $textRun = Invoke-DiagnosticProcess -TargetPath $goodProject -OutputFormat 'Text'
    $missingRun = Invoke-DiagnosticProcess -TargetPath (Join-Path $testRoot 'does-not-exist') -OutputFormat 'Json'
    $uncRun = Invoke-DiagnosticProcess -TargetPath '\\invalid-makerguard-host\never-connect' -OutputFormat 'Json'
    $providerRun = Invoke-DiagnosticProcess -TargetPath 'Env:\' -OutputFormat 'Json'
    $rootJunctionRun = Invoke-DiagnosticProcess -TargetPath $projectRootJunction -OutputFormat 'Json'

    Assert-DiagnosticTest -Condition ($goodRun.exitCode -eq 0) -Message 'Valid fixture did not exit 0'
    Assert-DiagnosticTest -Condition ($brokenRun.exitCode -eq 1) -Message 'Broken fixture did not exit 1'
    Assert-DiagnosticTest -Condition ($invalidRun.exitCode -eq 1) -Message 'Invalid package.json fixture did not exit 1'
    Assert-DiagnosticTest -Condition ($oversizedRun.exitCode -eq 1) -Message 'Oversized package.json fixture did not exit 1'
    Assert-DiagnosticTest -Condition ($taintedMetadataRun.exitCode -eq 1) -Message 'Tainted metadata fixture did not safely enter HOLD'
    Assert-DiagnosticTest -Condition ($dependencyLimitRun.exitCode -eq 1) -Message 'Dependency limit fixture did not enter HOLD'
    Assert-DiagnosticTest -Condition ($shadowedToolRun.exitCode -eq 1) -Message 'Project tool shadow fixture did not enter HOLD'
    Assert-DiagnosticTest -Condition ($reparseRun.exitCode -eq 0) -Message 'Reparse fixture did not safely exit 0'
    Assert-DiagnosticTest -Condition ($textRun.exitCode -eq 0) -Message 'Text mode did not exit 0 for valid fixture'
    Assert-DiagnosticTest -Condition ($missingRun.exitCode -eq 2) -Message 'Missing project path did not exit 2'
    Assert-DiagnosticTest -Condition ($uncRun.exitCode -eq 2) -Message 'UNC project path was not rejected before access'
    Assert-DiagnosticTest -Condition ($providerRun.exitCode -eq 2) -Message 'Non-filesystem provider path was not rejected'
    Assert-DiagnosticTest -Condition ($rootJunctionRun.exitCode -eq 2) -Message 'Project-root junction was not rejected'
    Assert-DiagnosticTest -Condition ([string]::IsNullOrWhiteSpace($goodRun.stderr)) -Message 'Valid fixture wrote stderr'

    $goodReport = $goodRun.stdout | ConvertFrom-Json -Depth 30
    $brokenReport = $brokenRun.stdout | ConvertFrom-Json -Depth 30
    $invalidReport = $invalidRun.stdout | ConvertFrom-Json -Depth 30
    $oversizedReport = $oversizedRun.stdout | ConvertFrom-Json -Depth 30
    $taintedMetadataReport = $taintedMetadataRun.stdout | ConvertFrom-Json -Depth 30
    $dependencyLimitReport = $dependencyLimitRun.stdout | ConvertFrom-Json -Depth 30
    $shadowedToolReport = $shadowedToolRun.stdout | ConvertFrom-Json -Depth 30
    $reparseReport = $reparseRun.stdout | ConvertFrom-Json -Depth 30
    $missingReport = $missingRun.stdout | ConvertFrom-Json -Depth 10
    $uncReport = $uncRun.stdout | ConvertFrom-Json -Depth 10
    $providerReport = $providerRun.stdout | ConvertFrom-Json -Depth 10
    $rootJunctionReport = $rootJunctionRun.stdout | ConvertFrom-Json -Depth 10

    Assert-DiagnosticTest -Condition (
        Test-Json -Json $goodRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Valid fixture report failed schema validation'
    Assert-DiagnosticTest -Condition (
        Test-Json -Json $brokenRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Broken fixture report failed schema validation'
    Assert-DiagnosticTest -Condition (
        Test-Json -Json $invalidRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Invalid package.json report failed schema validation'
    Assert-DiagnosticTest -Condition (
        Test-Json -Json $oversizedRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Oversized package.json report failed schema validation'
    Assert-DiagnosticTest -Condition (
        Test-Json -Json $taintedMetadataRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Tainted metadata report failed schema validation'
    Assert-DiagnosticTest -Condition (
        Test-Json -Json $dependencyLimitRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Dependency limit report failed schema validation'
    Assert-DiagnosticTest -Condition (
        Test-Json -Json $shadowedToolRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Project tool shadow report failed schema validation'
    Assert-DiagnosticTest -Condition (
        Test-Json -Json $reparseRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Reparse report failed schema validation'

    Assert-DiagnosticTest -Condition (
        $goodReport.dependencies.packageJsonStatus -eq 'VALID' -and
        $goodReport.dependencies.effectivePackageManager -eq 'npm' -and
        $goodReport.dependencies.lockfileStatus -eq 'VALID' -and
        $goodReport.dependencies.nodeModules.directDeclaredCount -eq 3 -and
        $goodReport.dependencies.nodeModules.metadataCheckedCount -eq 2 -and
        $goodReport.dependencies.nodeModules.missingCount -eq 0 -and
        $goodReport.dependencies.nodeModules.optionalMissingCount -eq 1 -and
        $goodReport.dependencies.nodeEngine.comparison -eq 'PASS' -and
        $goodReport.summary.errorCount -eq 0 -and
        @($goodReport.findings | ForEach-Object code) -contains 'DEPENDENCY.OPTIONAL_DEPENDENCY_MISSING'
    ) -Message 'Valid fixture was not recognized as internally consistent'

    $wrongResultCodeReport = Copy-TestJsonValue -Value $goodReport
    $wrongResultCodeReport.resultCode = 'ISSUES_FOUND'
    Assert-DiagnosticTest -Condition (
        -not (Test-Json -Json ($wrongResultCodeReport | ConvertTo-Json -Depth 30 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted resultCode inconsistent with summary counts'

    $duplicateToolReport = Copy-TestJsonValue -Value $goodReport
    $duplicateToolReport.host.tools[-1] = Copy-TestJsonValue -Value $duplicateToolReport.host.tools[0]
    Assert-DiagnosticTest -Condition (
        -not (Test-Json -Json ($duplicateToolReport | ConvertTo-Json -Depth 30 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted duplicate tool identities'

    $unsafePathReport = Copy-TestJsonValue -Value $goodReport
    $unsafePathReport.host.tools[0].selectedPath = '%USERPROFILE%\private\tool.exe'
    Assert-DiagnosticTest -Condition (
        -not (Test-Json -Json ($unsafePathReport | ConvertTo-Json -Depth 30 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted an unsanitized absolute tool path'

    $falseSafetyReport = Copy-TestJsonValue -Value $goodReport
    $falseSafetyReport.safety.networkOperationRequested = $true
    Assert-DiagnosticTest -Condition (
        -not (Test-Json -Json ($falseSafetyReport | ConvertTo-Json -Depth 30 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted a network-requesting read-only report'

    $brokenCodes = @($brokenReport.findings | ForEach-Object code)
    foreach ($requiredCode in @(
        'DEPENDENCY.MULTIPLE_PACKAGE_MANAGERS',
        'DEPENDENCY.LOCKFILE_SPEC_MISMATCH',
        'DEPENDENCY.DIRECT_DEPENDENCY_MISSING',
        'DEPENDENCY.INSTALLED_VERSION_MISMATCH',
        'DEPENDENCY.NODE_ENGINE_MISMATCH',
        'DEPENDENCY.NPM_VERSION_MISMATCH'
    )) {
        Assert-DiagnosticTest -Condition ($requiredCode -in $brokenCodes) `
            -Message ('Broken fixture did not produce {0}' -f $requiredCode)
    }
    Assert-DiagnosticTest -Condition (
        $brokenReport.summary.overallDisposition -eq 'HOLD' -and
        $brokenReport.resultCode -eq 'ISSUES_FOUND'
    ) -Message 'Broken fixture did not enter HOLD'
    Assert-DiagnosticTest -Condition (
        @($invalidReport.findings | ForEach-Object code) -contains 'DEPENDENCY.PACKAGE_JSON_INVALID'
    ) -Message 'Invalid package.json was not classified'
    Assert-DiagnosticTest -Condition (
        @($oversizedReport.findings | ForEach-Object code) -contains 'DEPENDENCY.PACKAGE_JSON_TOO_LARGE'
    ) -Message 'Oversized package.json did not stop at the read budget'
    $taintedCodes = @($taintedMetadataReport.findings | ForEach-Object code)
    Assert-DiagnosticTest -Condition (
        'DEPENDENCY.PACKAGE_MANAGER_UNRECOGNIZED' -in $taintedCodes -and
        'DEPENDENCY.NODE_ENGINE_RANGE_REDACTED' -in $taintedCodes -and
        'DEPENDENCY.DECLARATION_SHAPE_INVALID' -in $taintedCodes -and
        -not $taintedMetadataRun.stdout.Contains($metadataSecretMarker)
    ) -Message 'Untrusted package metadata was echoed instead of redacted'
    Assert-DiagnosticTest -Condition (
        @($dependencyLimitReport.findings | ForEach-Object code) -contains `
            'DEPENDENCY.DIRECT_DEPENDENCY_LIMIT_EXCEEDED' -and
        $dependencyLimitReport.dependencies.nodeModules.directDeclaredCount -eq 5001 -and
        $dependencyLimitReport.dependencies.nodeModules.metadataCheckedCount -eq 0
    ) -Message 'Direct dependency budget did not stop detailed traversal'
    $shadowedNodeTool = @($shadowedToolReport.host.tools | Where-Object name -eq 'node') | Select-Object -First 1
    $shadowedCodes = @($shadowedToolReport.findings | ForEach-Object code)
    Assert-DiagnosticTest -Condition (
        $shadowedNodeTool.status -eq 'PROJECT_SHADOWED' -and
        $shadowedNodeTool.versionStatus -eq 'SKIP' -and
        'HOST.NODE_PROJECT_SHADOW' -in $shadowedCodes -and
        'DEPENDENCY.NODE_RUNTIME_UNAVAILABLE' -in $shadowedCodes -and
        -not $shadowedToolRun.stdout.Contains($shadowMarker)
    ) -Message 'Project-local node.exe was executed, echoed, or not classified as shadowed'
    Assert-DiagnosticTest -Condition (
        $missingReport.errorCode -eq 'PROJECT_PATH_UNAVAILABLE'
    ) -Message 'Missing project path returned the wrong safe error code'
    Assert-DiagnosticTest -Condition (
        $uncReport.errorCode -eq 'PROJECT_PATH_REMOTE_UNSUPPORTED'
    ) -Message 'UNC path was not stopped by the local-only gate'
    Assert-DiagnosticTest -Condition (
        $providerReport.errorCode -eq 'PROJECT_PATH_NOT_FILESYSTEM'
    ) -Message 'Non-filesystem provider path returned the wrong safe error code'
    Assert-DiagnosticTest -Condition (
        $rootJunctionReport.errorCode -eq 'PROJECT_PATH_REPARSE_REFUSED'
    ) -Message 'Project-root junction returned the wrong safe error code'
    Assert-DiagnosticTest -Condition (
        $reparseReport.dependencies.nodeModules.reparsePointSkippedCount -eq 1 -and
        $reparseReport.dependencies.nodeModules.metadataCheckedCount -eq 0 -and
        $reparseReport.dependencies.nodeModules.invalidMetadataCount -eq 0 -and
        @($reparseReport.findings | ForEach-Object code) -contains 'DEPENDENCY.REPARSE_METADATA_SKIPPED'
    ) -Message 'node_modules junction was followed or not reported as skipped'

    foreach ($report in @(
        $goodReport,
        $brokenReport,
        $invalidReport,
        $oversizedReport,
        $taintedMetadataReport,
        $dependencyLimitReport,
        $shadowedToolReport,
        $reparseReport
    )) {
        $actualErrorCount = @($report.findings | Where-Object severity -eq 'ERROR').Count
        $actualWarningCount = @($report.findings | Where-Object severity -eq 'WARNING').Count
        $actualInfoCount = @($report.findings | Where-Object severity -eq 'INFO').Count
        $findingCodes = @($report.findings | ForEach-Object code)
        Assert-DiagnosticTest -Condition (
            $report.summary.errorCount -eq $actualErrorCount -and
            $report.summary.warningCount -eq $actualWarningCount -and
            $report.summary.infoCount -eq $actualInfoCount -and
            @($findingCodes | Sort-Object -Unique).Count -eq $findingCodes.Count
        ) -Message 'Report summary counts or finding-code uniqueness are inconsistent'
        Assert-DiagnosticTest -Condition (
            $report.safety.isolationMode -eq 'TRUSTED_LOCAL_NO_OS_SANDBOX' -and
            $report.safety.versionProcessEnvironment -eq 'ALLOWLISTED_NONSECRET' -and
            -not $report.safety.networkOperationRequested -and
            -not $report.safety.dependencyInstallRequested -and
            -not $report.safety.projectCodeExecutionRequested -and
            -not $report.safety.sensitiveFileReadRequested -and
            -not $report.safety.projectFileWriteRequested -and
            -not $report.safety.fileContentEmitted
        ) -Message 'Safety declaration changed from trusted-local read-only values'
    }
    Assert-DiagnosticTest -Condition (-not $brokenRun.stdout.Contains($secretMarker)) `
        -Message 'Sensitive .env content leaked into the report'
    Assert-DiagnosticTest -Condition (-not $invalidRun.stdout.Contains($secretMarker)) `
        -Message 'Sensitive .env content leaked from invalid fixture'
    Assert-DiagnosticTest -Condition (-not $reparseRun.stdout.Contains($secretMarker)) `
        -Message 'Content beyond the node_modules junction leaked into the report'
    Assert-DiagnosticTest -Condition (-not $brokenRun.stdout.Contains($brokenProject)) `
        -Message 'Absolute project path leaked into JSON report'
    Assert-DiagnosticTest -Condition (
        $textRun.stdout.Contains('未请求联网') -and
        $textRun.stdout.Contains('非密密环境白名单') -and
        $textRun.stdout.Contains('没有操作系统级沙箱')
    ) `
        -Message 'Text report omitted the plain-language safety receipt'

    $goodAfter = Get-TestSnapshot -Root $goodProject
    $brokenAfter = Get-TestSnapshot -Root $brokenProject
    $invalidAfter = Get-TestSnapshot -Root $invalidProject
    $oversizedAfter = Get-TestSnapshot -Root $oversizedProject
    $taintedMetadataAfter = Get-TestSnapshot -Root $taintedMetadataProject
    $dependencyLimitAfter = Get-TestSnapshot -Root $dependencyLimitProject
    $shadowedToolAfter = Get-TestSnapshot -Root $shadowedToolProject
    Assert-DiagnosticTest -Condition (Test-SnapshotsEqual -Before $goodBefore -After $goodAfter) `
        -Message 'Diagnostic changed the valid fixture'
    Assert-DiagnosticTest -Condition (Test-SnapshotsEqual -Before $brokenBefore -After $brokenAfter) `
        -Message 'Diagnostic changed the broken fixture'
    Assert-DiagnosticTest -Condition (Test-SnapshotsEqual -Before $invalidBefore -After $invalidAfter) `
        -Message 'Diagnostic changed the invalid fixture'
    Assert-DiagnosticTest -Condition (Test-SnapshotsEqual -Before $oversizedBefore -After $oversizedAfter) `
        -Message 'Diagnostic changed the oversized fixture'
    Assert-DiagnosticTest -Condition (
        Test-SnapshotsEqual -Before $taintedMetadataBefore -After $taintedMetadataAfter
    ) -Message 'Diagnostic changed the tainted metadata fixture'
    Assert-DiagnosticTest -Condition (
        Test-SnapshotsEqual -Before $dependencyLimitBefore -After $dependencyLimitAfter
    ) -Message 'Diagnostic changed the dependency limit fixture'
    Assert-DiagnosticTest -Condition (
        Test-SnapshotsEqual -Before $shadowedToolBefore -After $shadowedToolAfter
    ) -Message 'Diagnostic changed the project tool shadow fixture'
    Assert-DiagnosticTest -Condition (
        $reparsePackageBefore -eq (Get-FileHash -LiteralPath (Join-Path $reparseProject 'package.json') -Algorithm SHA256).Hash -and
        $reparseLockBefore -eq (Get-FileHash -LiteralPath (Join-Path $reparseProject 'package-lock.json') -Algorithm SHA256).Hash -and
        $outsideManifestBefore -eq (Get-FileHash -LiteralPath $outsideManifestPath -Algorithm SHA256).Hash
    ) -Message 'Diagnostic changed the reparse fixture or its junction target'
}
finally {
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot)
        $expectedPrefix = $tempParent + [System.IO.Path]::DirectorySeparatorChar
        $leafName = [System.IO.Path]::GetFileName($resolvedTestRoot)
        if (
            -not $resolvedTestRoot.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
            -not $leafName.StartsWith('makerguard-d1-test-', [System.StringComparison]::Ordinal)
        ) {
            throw 'Refusing to clean a test path outside the validated temporary root'
        }
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}

if ($failures.Count -gt 0) {
    [pscustomobject]@{
        ok = $false
        testVersion = 'V1.7-B1-D3'
        failureCount = $failures.Count
        failures = @($failures)
    } | ConvertTo-Json -Depth 8
    exit 1
}

[pscustomobject]@{
    ok = $true
    testVersion = 'V1.7-B1-D3'
    fixtureCount = 8
    semverCaseCount = $semverCases.Count
    schemaMutationCount = 4
    reportFormats = @('JSON', 'TEXT')
    targetMutationCount = 0
    sensitiveContentLeakCount = 0
} | ConvertTo-Json -Depth 8
exit 0
