[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$diagnosticScript = Join-Path $projectRoot 'skills\ship-ai-project-safely\scripts\invoke-diagnostics.ps1'
$reportSchema = Join-Path $projectRoot 'skills\ship-ai-project-safely\assets\diagnostic-report.schema.json'
$pwshCommand = (Get-Command pwsh.exe -ErrorAction Stop).Source
$utf8NoBom = [System.Text.UTF8Encoding]::new($false, $true)
$failures = [System.Collections.Generic.List[string]]::new()

function Assert-ShellTest {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if (-not $Condition) {
        [void]$script:failures.Add($Message)
    }
}

function Write-ShellTestText {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )
    [System.IO.File]::WriteAllText($Path, $Text, $script:utf8NoBom)
}

function Invoke-ShellDiagnosticProcess {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string]$OutputFormat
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
            throw 'SHELL_DIAGNOSTIC_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            try { $process.Kill($true) } catch { }
            throw 'SHELL_DIAGNOSTIC_PROCESS_TIMEOUT'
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

function Copy-ShellJsonValue {
    param([Parameter(Mandatory)][object]$Value)
    return ($Value | ConvertTo-Json -Depth 60 -Compress | ConvertFrom-Json -Depth 60)
}

function Get-ShellFileSnapshot {
    param([Parameter(Mandatory)][string[]]$Paths)

    $snapshot = [ordered]@{}
    foreach ($path in $Paths) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $snapshot[$path] = [pscustomobject][ordered]@{
            length = $item.Length
            lastWriteTimeUtc = $item.LastWriteTimeUtc
            hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        }
    }
    return ,$snapshot
}

function Test-ShellSnapshotsEqual {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Before,
        [Parameter(Mandatory)][System.Collections.IDictionary]$After
    )

    if ($Before.Count -ne $After.Count) {
        return $false
    }
    foreach ($path in $Before.Keys) {
        if (
            -not $After.Contains($path) -or
            $Before[$path].length -ne $After[$path].length -or
            $Before[$path].hash -ne $After[$path].hash -or
            $Before[$path].lastWriteTimeUtc -ne $After[$path].lastWriteTimeUtc
        ) {
            return $false
        }
    }
    return $true
}

$tempParent = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
)
$testRoot = Join-Path $tempParent ('makerguard-d3-test-{0}' -f [guid]::NewGuid().ToString('N'))
$goodProject = Join-Path $testRoot '正常-argv-项目'
$warningProject = Join-Path $testRoot 'warning-shell-project'
$brokenProject = Join-Path $testRoot 'broken-shell-project'
$oversizedProject = Join-Path $testRoot 'oversized-shell-project'
$outsideRoot = Join-Path $testRoot 'outside-shell-target'
$goodJunction = Join-Path $goodProject 'linked-outside'

try {
    $null = New-Item -ItemType Directory -Path `
        $goodProject, $warningProject, $brokenProject, $oversizedProject, $outsideRoot

    $secretMarker = 'D3_SECRET_COMMAND_TEXT_MUST_NOT_LEAK_7f4a'
    $outsideMarker = 'D3_OUTSIDE_JUNCTION_MUST_NOT_BE_PARSED_31c8'
    $goodScriptPath = Join-Path $goodProject 'good-argv.ps1'
    $goodScript = @(
        'param([string]$Tool, [string]$InputPath)'
        '$literal = ''single quoted value'''
        '$expanded = "prefix-$InputPath"'
        '$singleHere = @'''
        'literal here string'
        '''@'
        '$doubleHere = @"'
        'expanded $InputPath'
        '"@'
        ('$privateValue = ''{0}''' -f $secretMarker)
        '$literalStopToken = ''--%'''
        '$toolArgs = @(''--input'', $InputPath, ''--json'', ''{"ok":true}'')'
        '& $Tool @toolArgs'
        '& (''C:\Program Files\tool.exe'') @toolArgs'
        'Start-Process $Tool -Wait'
        'if ($LASTEXITCODE -ne 0) { throw ''TOOL_FAILED'' }'
    ) -join "`n"
    Write-ShellTestText -Path $goodScriptPath -Text $goodScript
    $goodEnvPath = Join-Path $goodProject '.env'
    Write-ShellTestText -Path $goodEnvPath -Text ('TOKEN={0}' -f $secretMarker)

    $formatControlCharacter = [char]0x202E
    $warningDirectoryName = '本地 定位{0}safe' -f $formatControlCharacter
    $warningScriptDirectory = Join-Path $warningProject $warningDirectoryName
    $null = New-Item -ItemType Directory -Path $warningScriptDirectory
    $warningScriptPath = Join-Path $warningScriptDirectory "warning developer's.ps1"
    $warningScript = @(
        'param([string]$Tool, [string]$InputPath)'
        '$toolArgs = @(''--input'', $InputPath)'
        'Start-Process -FilePath $Tool -ArgumentList $toolArgs -Wait'
        'Start-Process $Tool $toolArgs -Wait'
        'pwsh.exe -Command ''Write-Output ok'''
        'pwsh.exe -Command { Write-Output ''ok'' }'
        '& $Tool ''"quoted-path"'''
        'git.exe --% commit -m "literal"'
        ('$privateValue = ''{0}''' -f $secretMarker)
    ) -join "`n"
    Write-ShellTestText -Path $warningScriptPath -Text $warningScript

    $dangerScriptPath = Join-Path $brokenProject 'dangerous-shell.ps1'
    $dangerScript = @(
        'param([string]$InputPath, [string]$Encoded)'
        'Invoke-Expression $InputPath'
        'Microsoft.PowerShell.Utility\Invoke-Expression $InputPath'
        '& (''tool.exe --input '' + $InputPath)'
        '& ''literal.exe --mode fast'''
        '$commandLine = ''other.exe --mode fast'''
        '& $commandLine'
        'cmd.exe /d /c "echo $InputPath"'
        'powershell.exe -EncodedCommand $Encoded'
    ) -join "`n"
    Write-ShellTestText -Path $dangerScriptPath -Text $dangerScript
    $parseErrorPath = Join-Path $brokenProject 'parse-error.ps1'
    Write-ShellTestText -Path $parseErrorPath -Text 'Write-Output "unterminated'

    $oversizedScriptPath = Join-Path $oversizedProject 'large.ps1'
    Write-ShellTestText -Path $oversizedScriptPath -Text ('a' * 1048577)

    $outsideScriptPath = Join-Path $outsideRoot 'outside-danger.ps1'
    Write-ShellTestText -Path $outsideScriptPath -Text (
        'Invoke-Expression ''{0}''' -f $outsideMarker
    )
    $null = New-Item -ItemType Junction -Path $goodJunction -Target $outsideRoot

    $trackedPaths = @(
        $goodScriptPath,
        $goodEnvPath,
        $warningScriptPath,
        $dangerScriptPath,
        $parseErrorPath,
        $oversizedScriptPath,
        $outsideScriptPath
    )
    $beforeSnapshot = Get-ShellFileSnapshot -Paths $trackedPaths

    $goodRun = Invoke-ShellDiagnosticProcess -TargetPath $goodProject -OutputFormat 'Json'
    $warningRun = Invoke-ShellDiagnosticProcess -TargetPath $warningProject -OutputFormat 'Json'
    $brokenRun = Invoke-ShellDiagnosticProcess -TargetPath $brokenProject -OutputFormat 'Json'
    $repeatRun = Invoke-ShellDiagnosticProcess -TargetPath $brokenProject -OutputFormat 'Json'
    $oversizedRun = Invoke-ShellDiagnosticProcess -TargetPath $oversizedProject -OutputFormat 'Json'
    $textRun = Invoke-ShellDiagnosticProcess -TargetPath $warningProject -OutputFormat 'Text'
    $developerRun = Invoke-ShellDiagnosticProcess -TargetPath $warningProject `
        -OutputFormat 'DeveloperText'
    $developerRepeatRun = Invoke-ShellDiagnosticProcess -TargetPath $warningProject `
        -OutputFormat 'DeveloperText'
    $developerBrokenRun = Invoke-ShellDiagnosticProcess -TargetPath $brokenProject `
        -OutputFormat 'DeveloperText'
    $invalidFormatRun = Invoke-ShellDiagnosticProcess -TargetPath $warningProject `
        -OutputFormat 'NotAReportFormat'

    Assert-ShellTest -Condition ($goodRun.exitCode -eq 0) `
        -Message 'Recommended argv fixture did not exit 0'
    Assert-ShellTest -Condition ($warningRun.exitCode -eq 0) `
        -Message 'Warning-only shell fixture incorrectly entered HOLD'
    Assert-ShellTest -Condition ($brokenRun.exitCode -eq 1) `
        -Message 'Dangerous shell fixture did not enter HOLD'
    Assert-ShellTest -Condition ($repeatRun.exitCode -eq 1) `
        -Message 'Repeated dangerous shell fixture changed disposition'
    Assert-ShellTest -Condition ($oversizedRun.exitCode -eq 0) `
        -Message 'Oversized shell fixture should warn without parsing'
    Assert-ShellTest -Condition ($textRun.exitCode -eq 0) `
        -Message 'Warning-only text report returned the wrong exit code'
    Assert-ShellTest -Condition ($developerRun.exitCode -eq 0) `
        -Message 'Warning-only DeveloperText report returned the wrong exit code'
    Assert-ShellTest -Condition (
        $developerRepeatRun.exitCode -eq 0 -and
        $developerRepeatRun.stdout -ceq $developerRun.stdout
    ) -Message 'Repeated DeveloperText output was not deterministic'
    Assert-ShellTest -Condition ($developerBrokenRun.exitCode -eq 1) `
        -Message 'Dangerous DeveloperText report did not preserve HOLD exit code'
    Assert-ShellTest -Condition (
        $invalidFormatRun.exitCode -eq 2 -and
        [string]::IsNullOrWhiteSpace($invalidFormatRun.stderr) -and
        $invalidFormatRun.stdout.Contains('DIAGNOSTIC_FORMAT_UNSUPPORTED')
    ) -Message 'Unsupported report format did not return invocation exit code 2'
    foreach ($run in @($goodRun, $warningRun, $brokenRun, $repeatRun, $oversizedRun)) {
        Assert-ShellTest -Condition ([string]::IsNullOrWhiteSpace($run.stderr)) `
            -Message 'A JSON D3 fixture wrote stderr'
    }

    $goodReport = $goodRun.stdout | ConvertFrom-Json -Depth 60
    $warningReport = $warningRun.stdout | ConvertFrom-Json -Depth 60
    $brokenReport = $brokenRun.stdout | ConvertFrom-Json -Depth 60
    $repeatReport = $repeatRun.stdout | ConvertFrom-Json -Depth 60
    $oversizedReport = $oversizedRun.stdout | ConvertFrom-Json -Depth 60
    foreach ($run in @($goodRun, $warningRun, $brokenRun, $oversizedRun)) {
        Assert-ShellTest -Condition (
            Test-Json -Json $run.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
        ) -Message 'A D3 JSON report failed schema validation'
    }

    Assert-ShellTest -Condition (
        $goodReport.shellAnalysis.status -eq 'COMPLETE' -and
        $goodReport.shellAnalysis.candidateFileCount -eq 1 -and
        $goodReport.shellAnalysis.parsedFileCount -eq 1 -and
        $goodReport.shellAnalysis.issueCount -eq 0 -and
        $goodReport.shellAnalysis.reparsePointSkippedCount -eq 1 -and
        $goodReport.shellAnalysis.invocationCounts.callOperator -eq 2 -and
        $goodReport.shellAnalysis.invocationCounts.splattedArgument -ge 2 -and
        $goodReport.shellAnalysis.invocationCounts.dynamicCommandTarget -eq 1 -and
        $goodReport.shellAnalysis.invocationCounts.startProcess -eq 1 -and
        $goodReport.shellAnalysis.invocationCounts.stopParsingToken -eq 0 -and
        $goodReport.shellAnalysis.quoteCounts.singleQuotedHereString -ge 1 -and
        $goodReport.shellAnalysis.quoteCounts.doubleQuotedHereString -ge 1
    ) -Message 'Recommended argv fixture was misclassified or junction target was followed'

    $warningCodes = @($warningReport.findings | ForEach-Object code)
    foreach ($requiredCode in @(
        'SHELL.START_PROCESS_ARGUMENTLIST',
        'SHELL.NESTED_COMMAND_STRING',
        'SHELL.MANUAL_ARGUMENT_QUOTING',
        'SHELL.STOP_PARSING_TOKEN'
    )) {
        Assert-ShellTest -Condition ($requiredCode -in $warningCodes) `
            -Message ('Warning fixture did not produce {0}' -f $requiredCode)
    }
    Assert-ShellTest -Condition (
        @($warningReport.findings | Where-Object {
            $_.category -eq 'SHELL_SEMANTICS' -and $_.severity -eq 'ERROR'
        }).Count -eq 0 -and
        $warningReport.shellAnalysis.invocationCounts.startProcess -eq 2 -and
        $warningReport.shellAnalysis.invocationCounts.nestedShell -eq 2 -and
        $warningReport.shellAnalysis.invocationCounts.stopParsingToken -eq 1
    ) -Message 'Warning-only patterns were assigned the wrong severity or counts'
    Assert-ShellTest -Condition (
        @($warningReport.shellAnalysis.issues | Where-Object {
            $_.code -eq 'SHELL.START_PROCESS_ARGUMENTLIST'
        }).Count -eq 2
    ) -Message 'D3 did not detect both named and positional Start-Process arguments'

    $brokenCodes = @($brokenReport.findings | ForEach-Object code)
    foreach ($requiredCode in @(
        'SHELL.POWERSHELL_PARSE_ERROR',
        'SHELL.INVOKE_EXPRESSION',
        'SHELL.COMMAND_STRING_EXECUTION',
        'SHELL.DYNAMIC_NESTED_COMMAND',
        'SHELL.OPAQUE_ENCODED_COMMAND'
    )) {
        Assert-ShellTest -Condition ($requiredCode -in $brokenCodes) `
            -Message ('Dangerous fixture did not produce {0}' -f $requiredCode)
    }
    Assert-ShellTest -Condition (
        $brokenReport.resultCode -eq 'ISSUES_FOUND' -and
        $brokenReport.summary.overallDisposition -eq 'HOLD' -and
        $brokenReport.shellAnalysis.candidateFileCount -eq 2 -and
        $brokenReport.shellAnalysis.parsedFileCount -eq 1 -and
        $brokenReport.shellAnalysis.parseErrorFileCount -eq 1 -and
        $brokenReport.shellAnalysis.issueFileCount -eq 2 -and
        $brokenReport.shellAnalysis.issueCount -ge 5
    ) -Message 'Dangerous fixture summary or HOLD disposition is incorrect'
    Assert-ShellTest -Condition (
        @($brokenReport.shellAnalysis.issues | Where-Object {
            $_.code -eq 'SHELL.COMMAND_STRING_EXECUTION'
        }).Count -eq 3
    ) -Message 'D3 did not detect direct, literal, and same-scope indirect command strings'
    Assert-ShellTest -Condition (
        @($brokenReport.shellAnalysis.issues | Where-Object {
            $_.code -eq 'SHELL.INVOKE_EXPRESSION'
        }).Count -eq 2
    ) -Message 'D3 did not detect both direct and module-qualified Invoke-Expression'
    Assert-ShellTest -Condition (
        $brokenReport.shellAnalysis.aggregateAnalysisHash -eq `
            $repeatReport.shellAnalysis.aggregateAnalysisHash -and
        (($brokenReport.shellAnalysis.issues | ConvertTo-Json -Depth 20 -Compress) -eq
            ($repeatReport.shellAnalysis.issues | ConvertTo-Json -Depth 20 -Compress))
    ) -Message 'Repeated D3 scan changed stable issue evidence without file changes'

    $oversizedIssue = @($oversizedReport.shellAnalysis.issues) | Select-Object -First 1
    Assert-ShellTest -Condition (
        $oversizedReport.shellAnalysis.status -eq 'PARTIAL' -and
        $oversizedReport.shellAnalysis.candidateFileCount -eq 1 -and
        $oversizedReport.shellAnalysis.parseAttemptedFileCount -eq 0 -and
        $oversizedReport.shellAnalysis.oversizedFileSkippedCount -eq 1 -and
        $null -ne $oversizedIssue -and
        $oversizedIssue.code -eq 'SHELL.FILE_TOO_LARGE'
    ) -Message 'Oversized PowerShell file was parsed or not reported as partial'

    $rawPathMutation = Copy-ShellJsonValue -Value $brokenReport
    $rawPathMutation.shellAnalysis.issues[0] | Add-Member -NotePropertyName rawPath `
        -NotePropertyValue 'private\dangerous.ps1'
    Assert-ShellTest -Condition (
        -not (Test-Json -Json ($rawPathMutation | ConvertTo-Json -Depth 60 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'D3 schema accepted a raw source path'

    $sourceTextMutation = Copy-ShellJsonValue -Value $brokenReport
    $sourceTextMutation.shellAnalysis | Add-Member -NotePropertyName sourceText `
        -NotePropertyValue $secretMarker
    Assert-ShellTest -Condition (
        -not (Test-Json -Json ($sourceTextMutation | ConvertTo-Json -Depth 60 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'D3 schema accepted raw source text'

    $missingAnalysisMutation = Copy-ShellJsonValue -Value $brokenReport
    $missingAnalysisMutation.PSObject.Properties.Remove('shellAnalysis')
    Assert-ShellTest -Condition (
        -not (Test-Json -Json ($missingAnalysisMutation | ConvertTo-Json -Depth 60 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'D3 schema accepted a report without shellAnalysis'

    $wrongPolicyMutation = Copy-ShellJsonValue -Value $brokenReport
    $wrongPolicyMutation.shellAnalysis.analysisPolicy = 'EXECUTE_AND_GUESS'
    Assert-ShellTest -Condition (
        -not (Test-Json -Json ($wrongPolicyMutation | ConvertTo-Json -Depth 60 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'D3 schema accepted a non-static analysis policy'

    $wrongSeverityMutation = Copy-ShellJsonValue -Value $brokenReport
    $errorIssue = @($wrongSeverityMutation.shellAnalysis.issues | Where-Object severity -eq 'ERROR') |
        Select-Object -First 1
    $errorIssue.severity = 'WARNING'
    Assert-ShellTest -Condition (
        -not (Test-Json -Json ($wrongSeverityMutation | ConvertTo-Json -Depth 60 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'D3 schema accepted an error code downgraded to warning'

    foreach ($marker in @(
        $secretMarker,
        $outsideMarker,
        $goodProject,
        $warningProject,
        $brokenProject,
        $warningDirectoryName,
        "warning developer's.ps1",
        'dangerous-shell.ps1',
        'Invoke-Expression $InputPath',
        'tool.exe --input'
    )) {
        foreach ($run in @($goodRun, $warningRun, $brokenRun, $textRun)) {
            Assert-ShellTest -Condition (-not $run.stdout.Contains($marker)) `
                -Message ('D3 report leaked source content or path marker: {0}' -f $marker)
        }
    }
    Assert-ShellTest -Condition (
        $textRun.stdout.Contains('PowerShell 引号与参数') -and
        $textRun.stdout.Contains('高置信静态规则') -and
        $textRun.stdout.Contains('AST 解析不执行脚本')
    ) -Message 'D3 text report omitted its coverage or no-execution receipt'

    $expectedDeveloperPath = '本地 定位\u202Esafe/warning developer''s.ps1'
    Assert-ShellTest -Condition (
        [string]::IsNullOrWhiteSpace($developerRun.stderr) -and
        [string]::IsNullOrWhiteSpace($developerRepeatRun.stderr) -and
        [string]::IsNullOrWhiteSpace($developerBrokenRun.stderr) -and
        $developerRun.stdout.Contains('本地开发者报告，包含项目相对路径，请勿直接外发') -and
        $developerRun.stdout.Contains('PowerShell 本地定位') -and
        $developerRun.stdout.Contains('本地可定位问题') -and
        $developerRun.stdout.Contains(('[WARNING] {0}:3:1' -f $expectedDeveloperPath)) -and
        $developerRun.stdout.Contains('规则：SHELL.START_PROCESS_ARGUMENTLIST') -and
        $developerRun.stdout.Contains('问题：Start-Process 使用了 ArgumentList') -and
        $developerRun.stdout.Contains('原因：') -and
        $developerRun.stdout.Contains('建议：')
    ) -Message 'DeveloperText omitted the escaped local path, line, column, or remediation fields'
    Assert-ShellTest -Condition (
        $developerBrokenRun.stdout.Contains('[ERROR] dangerous-shell.ps1:2:1') -and
        $developerBrokenRun.stdout.Contains('规则：SHELL.INVOKE_EXPRESSION') -and
        $developerBrokenRun.stdout.Contains('[ERROR] parse-error.ps1:1:')
    ) -Message 'DeveloperText did not locate blocking and parse-error findings'
    foreach ($marker in @(
        $testRoot,
        $warningProject,
        [string]$formatControlCharacter,
        'Start-Process -FilePath $Tool -ArgumentList $toolArgs -Wait',
        'Invoke-Expression $InputPath',
        $secretMarker,
        $outsideMarker
    )) {
        foreach ($run in @($developerRun, $developerBrokenRun)) {
            Assert-ShellTest -Condition (-not $run.stdout.Contains($marker)) `
                -Message ('DeveloperText leaked an absolute path, control character, or source marker: {0}' -f $marker)
        }
    }
    Assert-ShellTest -Condition (
        [System.Text.UTF8Encoding]::new($false).GetByteCount($developerRun.stdout) -le 1MB -and
        [System.Text.UTF8Encoding]::new($false).GetByteCount($developerBrokenRun.stdout) -le 1MB
    ) -Message 'DeveloperText exceeded its 1 MiB output budget'

    $afterSnapshot = Get-ShellFileSnapshot -Paths $trackedPaths
    Assert-ShellTest -Condition (
        Test-ShellSnapshotsEqual -Before $beforeSnapshot -After $afterSnapshot
    ) -Message 'D3 diagnostic changed a fixture or junction target'
}
finally {
    if (Test-Path -LiteralPath $goodJunction) {
        $junctionItem = Get-Item -LiteralPath $goodJunction -Force
        if (($junctionItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
            throw 'Refusing to remove a D3 test path that is no longer a junction'
        }
        Remove-Item -LiteralPath $goodJunction -Force
    }
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot)
        $expectedPrefix = $tempParent + [System.IO.Path]::DirectorySeparatorChar
        $leafName = [System.IO.Path]::GetFileName($resolvedTestRoot)
        if (
            -not $resolvedTestRoot.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
            -not $leafName.StartsWith('makerguard-d3-test-', [System.StringComparison]::Ordinal)
        ) {
            throw 'Refusing to clean a D3 test path outside the validated temporary root'
        }
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}

if ($failures.Count -gt 0) {
    [pscustomobject][ordered]@{
        ok = $false
        testVersion = 'V1.7-B1-D3'
        failureCount = $failures.Count
        failures = @($failures)
    } | ConvertTo-Json -Depth 8
    exit 1
}

[pscustomobject][ordered]@{
    ok = $true
    testVersion = 'V1.7-B1-D3'
    fixtureCount = 4
    requiredDetectionCount = 9
    schemaMutationCount = 5
    reportFormats = @('JSON', 'TEXT', 'DEVELOPER_TEXT')
    targetMutationCount = 0
    sensitiveContentLeakCount = 0
} | ConvertTo-Json -Depth 8
exit 0
