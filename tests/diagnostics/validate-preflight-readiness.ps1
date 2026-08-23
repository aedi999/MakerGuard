[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$skillRoot = Join-Path $projectRoot 'skills\ship-ai-project-safely'
$preflightScript = Join-Path $skillRoot 'scripts\invoke-preflight.ps1'
$hostScript = Join-Path $skillRoot 'scripts\probe-host.ps1'
$dependencyScript = Join-Path $skillRoot 'scripts\check-dependencies.ps1'
$readinessScript = Join-Path $skillRoot 'scripts\check-project-readiness.ps1'
$reportSchema = Join-Path $skillRoot 'assets\preflight-report.schema.json'
$pwshCommand = (Get-Command pwsh.exe -ErrorAction Stop).Source
$strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
$failures = [System.Collections.Generic.List[string]]::new()
$assertionCount = 0

function Assert-PreflightTest {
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

function Write-PreflightTestText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    [System.IO.File]::WriteAllText($Path, $Text, $script:strictUtf8)
}

function Write-PreflightTestJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][object]$Value
    )

    $json = $Value | ConvertTo-Json -Depth 30
    Write-PreflightTestText -Path $Path -Text $json
}

function Initialize-PreparedGenericFixture {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $null = New-Item -ItemType Directory -Path $Path -Force
    $editorConfig = @'
root = true

[*]
charset = utf-8
end_of_line = lf
insert_final_newline = true
'@
    Write-PreflightTestText -Path (Join-Path $Path '.editorconfig') -Text $editorConfig
    Write-PreflightTestText -Path (Join-Path $Path '.gitattributes') -Text "* text=auto eol=lf`n"
}

function New-PreflightFakeEnvironment {
    [CmdletBinding()]
    param([switch]$IncludeNodeNpm)

    $tools = [System.Collections.Generic.List[object]]::new()
    [void]$tools.Add([pscustomobject][ordered]@{
        name = 'git'
        status = 'FOUND'
        candidateCount = 1
        versionStatus = 'PASS'
        version = '2.54.0'
    })
    if ($IncludeNodeNpm) {
        [void]$tools.Add([pscustomobject][ordered]@{
            name = 'node'
            status = 'FOUND'
            candidateCount = 1
            versionStatus = 'PASS'
            version = '24.16.0'
        })
        [void]$tools.Add([pscustomobject][ordered]@{
            name = 'npm'
            status = 'FOUND'
            candidateCount = 1
            versionStatus = 'PASS'
            version = '10.9.0'
        })
    }

    return [pscustomobject][ordered]@{
        platform = 'WINDOWS'
        powershell = [pscustomobject][ordered]@{
            edition = 'Core'
            version = '7.6.3'
            supported = $true
        }
        tools = @($tools)
    }
}

function Get-PreflightTestSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $snapshot = [ordered]@{}
    foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File -Force) {
        $relative = [System.IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\', '/')
        $snapshot[$relative] = [pscustomobject][ordered]@{
            length = $file.Length
            lastWriteTimeUtcTicks = $file.LastWriteTimeUtc.Ticks
            hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
    }
    return ,$snapshot
}

function Test-PreflightSnapshotsEqual {
    [CmdletBinding()]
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
        if (
            $Before[$key].length -ne $After[$key].length -or
            $Before[$key].lastWriteTimeUtcTicks -ne $After[$key].lastWriteTimeUtcTicks -or
            $Before[$key].hash -ne $After[$key].hash
        ) {
            return $false
        }
    }
    return $true
}

function Copy-PreflightJsonValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Value)

    return ($Value | ConvertTo-Json -Depth 40 -Compress | ConvertFrom-Json -Depth 40)
}

function Test-PreflightSchemaInstance {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Value)

    try {
        $json = $Value | ConvertTo-Json -Depth 40 -Compress
        return [bool](Test-Json -Json $json -SchemaFile $script:reportSchema -ErrorAction Stop)
    }
    catch {
        return $false
    }
}

function Invoke-PreflightTestProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$ProjectType,
        [Parameter(Mandatory)][string]$TargetPlatform,
        [Parameter(Mandatory)][string]$LineEndingPolicy,
        [Parameter(Mandatory)][ValidateSet('Text', 'Json')][string]$OutputFormat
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
        '-NoLogo',
        '-NoProfile',
        '-File',
        $script:preflightScript,
        '-ProjectPath',
        $TargetPath,
        '-ProjectType',
        $ProjectType,
        '-TargetPlatform',
        $TargetPlatform,
        '-LineEndingPolicy',
        $LineEndingPolicy,
        '-Format',
        $OutputFormat
    )) {
        [void]$startInfo.ArgumentList.Add($argument)
    }

    $process = [System.Diagnostics.Process]::new()
    try {
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'PREFLIGHT_TEST_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            try {
                $process.Kill($true)
            }
            catch {
            }
            throw 'PREFLIGHT_TEST_PROCESS_TIMEOUT'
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

. $hostScript
. $dependencyScript
. $readinessScript

$temporaryBase = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$temporaryRoot = Join-Path $temporaryBase ('makerguard-preflight-{0}' -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $temporaryRoot

try {
    $fixedTime = [DateTimeOffset]'2026-01-01T00:00:00Z'
    $genericEnvironment = New-PreflightFakeEnvironment
    $nodeEnvironment = New-PreflightFakeEnvironment -IncludeNodeNpm

    $unspecifiedFixture = Join-Path $temporaryRoot 'unspecified'
    $null = New-Item -ItemType Directory -Path $unspecifiedFixture
    $unspecifiedReport = Get-MakerGuardProjectReadiness $unspecifiedFixture 'Unspecified' 'Unspecified' 'Unspecified' $genericEnvironment $fixedTime
    Assert-PreflightTest -Condition (
        $unspecifiedReport.readiness -eq 'DECISIONS_REQUIRED' -and
        $unspecifiedReport.overallDisposition -eq 'HOLD' -and
        $unspecifiedReport.summary.decisionRequiredCount -eq 3
    ) -Message 'Unspecified inputs did not produce DECISIONS_REQUIRED/HOLD'

    $emptyGenericFixture = Join-Path $temporaryRoot 'empty-generic'
    $null = New-Item -ItemType Directory -Path $emptyGenericFixture
    $emptyGenericReport = Get-MakerGuardProjectReadiness $emptyGenericFixture 'Generic' 'CrossPlatform' 'LF' $genericEnvironment $fixedTime
    $emptyGenericActionIds = @($emptyGenericReport.preparationPlan.actionId)
    Assert-PreflightTest -Condition (
        $emptyGenericReport.readiness -eq 'ACTIONS_REQUIRED' -and
        $emptyGenericActionIds -contains 'CREATE_EDITORCONFIG' -and
        $emptyGenericActionIds -contains 'CREATE_GITATTRIBUTES'
    ) -Message 'Empty specified Generic project did not request both root configuration files'
    $expectedSequences = 1..$emptyGenericReport.preparationPlan.Count
    Assert-PreflightTest -Condition (
        (@($emptyGenericReport.preparationPlan.sequence) -join ',') -ceq ($expectedSequences -join ',') -and
        @($emptyGenericActionIds | Select-Object -Unique).Count -eq $emptyGenericActionIds.Count
    ) -Message 'Preparation actions were not unique and sequential'

    $preparedFixture = Join-Path $temporaryRoot 'prepared-generic'
    Initialize-PreparedGenericFixture -Path $preparedFixture
    $preparedSnapshotBefore = Get-PreflightTestSnapshot -Root $preparedFixture
    $preparedParameters = @{
        ProjectRoot = $preparedFixture
        ProjectType = 'Generic'
        TargetPlatform = 'CrossPlatform'
        LineEndingPolicy = 'LF'
        HostEnvironment = $genericEnvironment
        GeneratedAt = $fixedTime
    }
    $preparedReport = Get-MakerGuardProjectReadiness @preparedParameters
    $preparedReportAgain = Get-MakerGuardProjectReadiness @preparedParameters
    $preparedSnapshotAfter = Get-PreflightTestSnapshot -Root $preparedFixture
    Assert-PreflightTest -Condition (
        $preparedReport.readiness -eq 'READY' -and
        $preparedReport.overallDisposition -eq 'CONTINUE' -and
        $preparedReport.summary.requiredActionCount -eq 0
    ) -Message 'Prepared Generic fixture was not READY/CONTINUE'
    Assert-PreflightTest -Condition (
        (Test-PreflightSnapshotsEqual -Before $preparedSnapshotBefore -After $preparedSnapshotAfter)
    ) -Message 'In-process readiness check changed fixture bytes or mtime'
    Assert-PreflightTest -Condition (
        ($preparedReport | ConvertTo-Json -Depth 40 -Compress) -ceq
        ($preparedReportAgain | ConvertTo-Json -Depth 40 -Compress)
    ) -Message 'Repeated readiness checks were not deterministic with a fixed timestamp'
    Assert-PreflightTest (Test-PreflightSchemaInstance -Value $preparedReport) 'Prepared Generic report did not satisfy preflight schema'

    $nodeMissingPackageFixture = Join-Path $temporaryRoot 'node-missing-package'
    Initialize-PreparedGenericFixture -Path $nodeMissingPackageFixture
    $nodeMissingPackageReport = Get-MakerGuardProjectReadiness $nodeMissingPackageFixture 'NodeNpm' 'CrossPlatform' 'LF' $nodeEnvironment $fixedTime
    Assert-PreflightTest -Condition (
        $nodeMissingPackageReport.readiness -eq 'ACTIONS_REQUIRED' -and
        @($nodeMissingPackageReport.preparationPlan.actionId) -contains 'CREATE_PACKAGE_JSON'
    ) -Message 'NodeNpm fixture without package.json did not request package metadata'

    $nodePreparedFixture = Join-Path $temporaryRoot 'node-prepared'
    Initialize-PreparedGenericFixture -Path $nodePreparedFixture
    Write-PreflightTestJson -Path (Join-Path $nodePreparedFixture 'package.json') -Value ([ordered]@{
        name = 'preflight-fixture'
        version = '1.0.0'
        packageManager = 'npm@10.9.0'
        engines = [ordered]@{
            node = '>=20 <26'
        }
    })
    $nodePreparedReport = Get-MakerGuardProjectReadiness $nodePreparedFixture 'NodeNpm' 'CrossPlatform' 'LF' $nodeEnvironment $fixedTime
    Assert-PreflightTest -Condition (
        $nodePreparedReport.readiness -eq 'READY' -and
        $nodePreparedReport.dependencies.effectivePackageManager -eq 'npm' -and
        $nodePreparedReport.dependencies.nodeEngineStatus -eq 'READY'
    ) -Message 'Prepared npm metadata fixture was not READY'
    Assert-PreflightTest (Test-PreflightSchemaInstance -Value $nodePreparedReport) 'Prepared npm report did not satisfy preflight schema'

    $missingNodeEnvironment = [pscustomobject][ordered]@{
        platform = 'WINDOWS'
        powershell = [pscustomobject][ordered]@{
            edition = 'Core'
            version = '7.6.3'
            supported = $true
        }
        tools = @(
            [pscustomobject][ordered]@{
                name = 'git'
                status = 'FOUND'
                candidateCount = 1
                versionStatus = 'PASS'
                version = '2.54.0'
            },
            [pscustomobject][ordered]@{
                name = 'node'
                status = 'MISSING'
                candidateCount = 0
                versionStatus = 'SKIP'
                version = $null
            },
            [pscustomobject][ordered]@{
                name = 'npm'
                status = 'MISSING'
                candidateCount = 0
                versionStatus = 'SKIP'
                version = $null
            }
        )
    }
    $nodeMissingHostReport = Get-MakerGuardProjectReadiness $nodePreparedFixture 'NodeNpm' 'CrossPlatform' 'LF' $missingNodeEnvironment $fixedTime
    Assert-PreflightTest -Condition (
        $nodeMissingHostReport.readiness -eq 'BLOCKED' -and
        @($nodeMissingHostReport.checks.reasonCode) -contains 'NODE_MISSING' -and
        @($nodeMissingHostReport.checks.reasonCode) -contains 'NPM_MISSING' -and
        @($nodeMissingHostReport.preparationPlan.actionId) -contains 'INSTALL_OR_REPAIR_NODE' -and
        @($nodeMissingHostReport.preparationPlan.actionId) -contains 'INSTALL_OR_REPAIR_NPM'
    ) -Message 'NodeNpm profile did not block missing Node/npm host tools'
    Assert-PreflightTest (Test-PreflightSchemaInstance -Value $nodeMissingHostReport) 'Missing Node/npm host report did not satisfy preflight schema'

    $invalidUtf8Fixture = Join-Path $temporaryRoot 'invalid-utf8'
    Initialize-PreparedGenericFixture -Path $invalidUtf8Fixture
    [System.IO.File]::WriteAllBytes(
        (Join-Path $invalidUtf8Fixture '.editorconfig'),
        [byte[]]@(0xC3, 0x28)
    )
    $invalidUtf8Report = Get-MakerGuardProjectReadiness $invalidUtf8Fixture 'Generic' 'CrossPlatform' 'LF' $genericEnvironment $fixedTime
    Assert-PreflightTest -Condition (
        $invalidUtf8Report.readiness -eq 'BLOCKED' -and
        @($invalidUtf8Report.checks.reasonCode) -contains 'EDITORCONFIG_INVALID_UTF8'
    ) -Message 'Invalid UTF-8 .editorconfig was not blocked'

    $oversizedFixture = Join-Path $temporaryRoot 'oversized'
    Initialize-PreparedGenericFixture -Path $oversizedFixture
    [System.IO.File]::WriteAllBytes(
        (Join-Path $oversizedFixture '.gitattributes'),
        [byte[]]::new(65537)
    )
    $oversizedReport = Get-MakerGuardProjectReadiness $oversizedFixture 'Generic' 'CrossPlatform' 'LF' $genericEnvironment $fixedTime
    Assert-PreflightTest -Condition (
        $oversizedReport.readiness -eq 'BLOCKED' -and
        @($oversizedReport.checks.reasonCode) -contains 'GITATTRIBUTES_OVERSIZED'
    ) -Message 'Oversized .gitattributes was not blocked'

    $reparseFixture = Join-Path $temporaryRoot 'reparse-config'
    $reparseTarget = Join-Path $temporaryRoot 'reparse-target'
    $null = New-Item -ItemType Directory -Path $reparseFixture
    $null = New-Item -ItemType Directory -Path $reparseTarget
    Write-PreflightTestText -Path (Join-Path $reparseFixture '.gitattributes') -Text "* text=auto eol=lf`n"
    $junctionPath = Join-Path $reparseFixture '.editorconfig'
    try {
        $null = New-Item -ItemType Junction -Path $junctionPath -Target $reparseTarget -ErrorAction Stop
        $reparseReport = Get-MakerGuardProjectReadiness $reparseFixture 'Generic' 'CrossPlatform' 'LF' $genericEnvironment $fixedTime
        Assert-PreflightTest -Condition (
            $reparseReport.readiness -eq 'BLOCKED' -and
            @($reparseReport.checks.reasonCode) -contains 'EDITORCONFIG_REPARSE'
        ) -Message 'Reparse-point .editorconfig was not blocked'
    }
    finally {
        if (Test-Path -LiteralPath $junctionPath) {
            [System.IO.Directory]::Delete($junctionPath)
        }
    }

    $rawPathMutant = Copy-PreflightJsonValue -Value $preparedReport
    $rawPathMutant.project | Add-Member -NotePropertyName rawPath -NotePropertyValue $preparedFixture
    Assert-PreflightTest (-not (Test-PreflightSchemaInstance -Value $rawPathMutant)) 'Schema accepted rawPath injection'

    $sourceTextMutant = Copy-PreflightJsonValue -Value $preparedReport
    $sourceTextMutant.checks[0] | Add-Member -NotePropertyName sourceText -NotePropertyValue 'secret'
    Assert-PreflightTest (-not (Test-PreflightSchemaInstance -Value $sourceTextMutant)) 'Schema accepted sourceText injection'

    $messageMutant = Copy-PreflightJsonValue -Value $emptyGenericReport
    $messageMutant.preparationPlan[0] | Add-Member -NotePropertyName message -NotePropertyValue 'arbitrary'
    Assert-PreflightTest (-not (Test-PreflightSchemaInstance -Value $messageMutant)) 'Schema accepted arbitrary action message'

    $reasonMutant = Copy-PreflightJsonValue -Value $preparedReport
    $reasonMutant.checks[0].reasonCode = 'ARBITRARY_REASON'
    Assert-PreflightTest (-not (Test-PreflightSchemaInstance -Value $reasonMutant)) 'Schema accepted an arbitrary reason code'

    $dispositionMutant = Copy-PreflightJsonValue -Value $preparedReport
    $dispositionMutant.overallDisposition = 'HOLD'
    Assert-PreflightTest (-not (Test-PreflightSchemaInstance -Value $dispositionMutant)) 'Schema accepted READY with HOLD'

    $emptyActionMutant = Copy-PreflightJsonValue -Value $preparedReport
    $emptyActionMutant.readiness = 'ACTIONS_REQUIRED'
    $emptyActionMutant.overallDisposition = 'HOLD'
    Assert-PreflightTest (-not (Test-PreflightSchemaInstance -Value $emptyActionMutant)) 'Schema accepted ACTIONS_REQUIRED without an action finding'

    $validInvocationError = [pscustomobject][ordered]@{
        schemaVersion = '1.0.0'
        preflightVersion = 'V1.8-B1-R0'
        ok = $false
        errorCode = 'PROJECT_PATH_UNAVAILABLE'
    }
    Assert-PreflightTest (Test-PreflightSchemaInstance -Value $validInvocationError) 'Schema rejected valid invocation error'
    $errorMessageMutant = Copy-PreflightJsonValue -Value $validInvocationError
    $errorMessageMutant | Add-Member -NotePropertyName message -NotePropertyValue 'arbitrary error text'
    Assert-PreflightTest (-not (Test-PreflightSchemaInstance -Value $errorMessageMutant)) 'Schema accepted arbitrary invocation error text'

    $processSnapshotBefore = Get-PreflightTestSnapshot -Root $preparedFixture
    $jsonProcess = Invoke-PreflightTestProcess $preparedFixture 'Generic' 'CrossPlatform' 'LF' 'Json'
    $processSnapshotAfter = Get-PreflightTestSnapshot -Root $preparedFixture
    Assert-PreflightTest -Condition (
        $jsonProcess.exitCode -in @(0, 1) -and
        [string]::IsNullOrWhiteSpace($jsonProcess.stderr)
    ) -Message 'Preflight JSON process failed unexpectedly'
    $jsonProcessReport = $jsonProcess.stdout | ConvertFrom-Json -Depth 40
    Assert-PreflightTest (Test-PreflightSchemaInstance -Value $jsonProcessReport) 'Preflight process JSON did not satisfy schema'
    Assert-PreflightTest -Condition (
        ($jsonProcess.exitCode -eq 0) -eq ($jsonProcessReport.readiness -eq 'READY')
    ) -Message 'Preflight process exit code did not match readiness'
    Assert-PreflightTest -Condition (
        Test-PreflightSnapshotsEqual -Before $processSnapshotBefore -After $processSnapshotAfter
    ) -Message 'Preflight process changed fixture bytes or mtime'
    Assert-PreflightTest -Condition (
        -not $jsonProcess.stdout.Contains($preparedFixture, [System.StringComparison]::OrdinalIgnoreCase) -and
        -not $jsonProcess.stdout.Contains('root = true', [System.StringComparison]::Ordinal)
    ) -Message 'Preflight JSON emitted project path or configuration content'
    Assert-PreflightTest -Condition (
        [System.Text.Encoding]::UTF8.GetByteCount($jsonProcess.stdout) -le 262144
    ) -Message 'Preflight JSON exceeded output budget'

    $textProcess = Invoke-PreflightTestProcess $preparedFixture 'Generic' 'CrossPlatform' 'LF' 'Text'
    Assert-PreflightTest -Condition (
        -not $textProcess.stdout.Contains($preparedFixture, [System.StringComparison]::OrdinalIgnoreCase) -and
        $textProcess.stdout.Contains('开工前只读预检', [System.StringComparison]::Ordinal)
    ) -Message 'Text report leaked the project path or omitted its fixed heading'

    $missingPath = Join-Path $temporaryRoot 'does-not-exist'
    $invalidProcess = Invoke-PreflightTestProcess $missingPath 'Generic' 'CrossPlatform' 'LF' 'Json'
    $invalidProcessReport = $invalidProcess.stdout | ConvertFrom-Json -Depth 10
    Assert-PreflightTest -Condition (
        $invalidProcess.exitCode -eq 2 -and
        $invalidProcessReport.errorCode -eq 'PROJECT_PATH_UNAVAILABLE' -and
        (Test-PreflightSchemaInstance -Value $invalidProcessReport)
    ) -Message 'Unavailable project path did not return schema-valid exit 2 error'
}
finally {
    $resolvedTemporaryRoot = [System.IO.Path]::GetFullPath($temporaryRoot)
    $temporaryPrefix = $temporaryBase.TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    ) + [System.IO.Path]::DirectorySeparatorChar
    if (-not $resolvedTemporaryRoot.StartsWith(
        $temporaryPrefix,
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        throw 'REFUSING_OUTSIDE_TEMP_CLEANUP'
    }
    if (Test-Path -LiteralPath $resolvedTemporaryRoot) {
        Remove-Item -LiteralPath $resolvedTemporaryRoot -Recurse -Force
    }
}

if ($failures.Count -gt 0) {
    [pscustomobject][ordered]@{
        ok = $false
        preflightVersion = 'V1.8-B1-R0'
        assertionCount = $assertionCount
        failureCount = $failures.Count
        failures = @($failures)
    } | ConvertTo-Json -Depth 8
    exit 1
}

[pscustomobject][ordered]@{
    ok = $true
    preflightVersion = 'V1.8-B1-R0'
    assertionCount = $assertionCount
    schemaMutantsRejected = 7
    readOnlySnapshotVerified = $true
} | ConvertTo-Json -Depth 8
exit 0
