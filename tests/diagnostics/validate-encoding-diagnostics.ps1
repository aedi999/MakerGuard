[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDirectory = Split-Path -Parent $PSCommandPath
$projectRoot = (Resolve-Path -LiteralPath (Join-Path $testDirectory '..\..')).Path
$diagnosticScript = Join-Path $projectRoot 'skills\ship-ai-project-safely\scripts\invoke-diagnostics.ps1'
$hostScript = Join-Path $projectRoot 'skills\ship-ai-project-safely\scripts\probe-host.ps1'
$encodingScript = Join-Path $projectRoot 'skills\ship-ai-project-safely\scripts\check-encoding.ps1'
$reportSchema = Join-Path $projectRoot 'skills\ship-ai-project-safely\assets\diagnostic-report.schema.json'
$pwshCommand = (Get-Command pwsh.exe -ErrorAction Stop).Source
$utf8NoBom = [System.Text.UTF8Encoding]::new($false, $true)
$utf8Bom = [System.Text.UTF8Encoding]::new($true, $true)
$failures = [System.Collections.Generic.List[string]]::new()

function Assert-EncodingTest {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if (-not $Condition) {
        [void]$script:failures.Add($Message)
    }
}

function Write-TestBytes {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes
    )
    [System.IO.File]::WriteAllBytes($Path, $Bytes)
}

function Write-Utf8TestText {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )
    Write-TestBytes -Path $Path -Bytes $script:utf8NoBom.GetBytes($Text)
}

function Join-EncodingBytes {
    param(
        [Parameter(Mandatory)][System.Text.Encoding]$Encoding,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [switch]$WithPreamble
    )
    $body = $Encoding.GetBytes($Text)
    if ($WithPreamble) {
        return ,[byte[]]($Encoding.GetPreamble() + $body)
    }
    return ,[byte[]]$body
}

function Invoke-EncodingDiagnosticProcess {
    param(
        [Parameter(Mandatory)][string]$TargetPath,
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
            throw 'ENCODING_DIAGNOSTIC_PROCESS_START_FAILED'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            try { $process.Kill($true) } catch { }
            throw 'ENCODING_DIAGNOSTIC_PROCESS_TIMEOUT'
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

function Copy-EncodingJsonValue {
    param([Parameter(Mandatory)][object]$Value)
    return ($Value | ConvertTo-Json -Depth 50 -Compress | ConvertFrom-Json -Depth 50)
}

function Get-ExplicitFileSnapshot {
    param([Parameter(Mandatory)][string[]]$Paths)

    $snapshot = [ordered]@{}
    foreach ($path in $Paths) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $snapshot[$path] = [pscustomobject][ordered]@{
            length = $item.Length
            hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        }
    }
    return ,$snapshot
}

function Test-ExplicitSnapshotsEqual {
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
            $Before[$path].hash -ne $After[$path].hash
        ) {
            return $false
        }
    }
    return $true
}

. $hostScript
. $encodingScript

[System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
$gbk = [System.Text.Encoding]::GetEncoding(
    936,
    [System.Text.EncoderFallback]::ExceptionFallback,
    [System.Text.DecoderFallback]::ExceptionFallback
)
$classificationCases = @(
    [pscustomobject]@{ Name = 'ascii'; Bytes = $utf8NoBom.GetBytes("alpha`n"); Expected = 'ASCII'; LineEnding = 'LF' }
    [pscustomobject]@{ Name = 'utf8'; Bytes = $utf8NoBom.GetBytes("中文`n"); Expected = 'UTF8_NO_BOM'; LineEnding = 'LF' }
    [pscustomobject]@{ Name = 'utf8-bom'; Bytes = (Join-EncodingBytes -Encoding $utf8Bom -Text "alpha`n" -WithPreamble); Expected = 'UTF8_BOM'; LineEnding = 'LF' }
    [pscustomobject]@{ Name = 'utf16le-bom'; Bytes = (Join-EncodingBytes -Encoding ([Text.UnicodeEncoding]::new($false, $true, $true)) -Text "alpha`r`n" -WithPreamble); Expected = 'UTF16LE_BOM'; LineEnding = 'CRLF' }
    [pscustomobject]@{ Name = 'utf16be-bom'; Bytes = (Join-EncodingBytes -Encoding ([Text.UnicodeEncoding]::new($true, $true, $true)) -Text "alpha`r" -WithPreamble); Expected = 'UTF16BE_BOM'; LineEnding = 'CR' }
    [pscustomobject]@{ Name = 'utf32le-bom'; Bytes = (Join-EncodingBytes -Encoding ([Text.UTF32Encoding]::new($false, $true, $true)) -Text "alpha`n" -WithPreamble); Expected = 'UTF32LE_BOM'; LineEnding = 'LF' }
    [pscustomobject]@{ Name = 'utf32be-bom'; Bytes = (Join-EncodingBytes -Encoding ([Text.UTF32Encoding]::new($true, $true, $true)) -Text "alpha`n" -WithPreamble); Expected = 'UTF32BE_BOM'; LineEnding = 'LF' }
    [pscustomobject]@{ Name = 'utf16le-no-bom'; Bytes = (Join-EncodingBytes -Encoding ([Text.UnicodeEncoding]::new($false, $false, $true)) -Text 'alpha'); Expected = 'UTF16LE_NO_BOM'; LineEnding = 'NONE' }
    [pscustomobject]@{ Name = 'utf16be-no-bom'; Bytes = (Join-EncodingBytes -Encoding ([Text.UnicodeEncoding]::new($true, $false, $true)) -Text 'alpha'); Expected = 'UTF16BE_NO_BOM'; LineEnding = 'NONE' }
    [pscustomobject]@{ Name = 'gbk'; Bytes = $gbk.GetBytes("中文`r`n"); Expected = 'GBK_COMPATIBLE'; LineEnding = 'CRLF' }
    [pscustomobject]@{ Name = 'unknown'; Bytes = [byte[]](0x81); Expected = 'UNKNOWN_OR_BINARY'; LineEnding = 'NOT_ANALYZED' }
)
foreach ($case in $classificationCases) {
    $classification = Get-MakerGuardTextClassification -Bytes $case.Bytes
    Assert-EncodingTest -Condition (
        $classification.encoding -eq $case.Expected -and
        $classification.lineEnding -eq $case.LineEnding
    ) -Message ('Classification failed for {0}: got {1}/{2}' -f `
        $case.Name, $classification.encoding, $classification.lineEnding)
}

$tempParent = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
)
$testRoot = Join-Path $tempParent ('makerguard-d2-test-{0}' -f [guid]::NewGuid().ToString('N'))
$goodProject = Join-Path $testRoot '正常-编码-项目'
$brokenProject = Join-Path $testRoot 'broken-encoding-project'
$oversizedProject = Join-Path $testRoot 'oversized-text-project'
$outsideRoot = Join-Path $testRoot 'outside-junction-target'
$goodJunction = Join-Path $goodProject 'linked-outside'
$brokenJunction = Join-Path $brokenProject 'linked-outside'

try {
    $goodSource = Join-Path $goodProject 'src\中文目录'
    $brokenSource = Join-Path $brokenProject 'src\中文目录'
    $null = New-Item -ItemType Directory -Path `
        $goodSource, $brokenSource, (Join-Path $goodProject 'node_modules'), `
        (Join-Path $goodProject 'logs'), (Join-Path $brokenProject 'node_modules'), `
        $oversizedProject, $outsideRoot

    $secretMarker = 'D2_SECRET_CONTENT_MUST_NEVER_LEAK_84ad'
    $outsideMarker = 'D2_JUNCTION_TARGET_MUST_NEVER_BE_READ_225b'
    $goodFiles = @(
        Join-Path $goodSource 'clean.ts'
        Join-Path $goodProject 'script.ps1'
        Join-Path $goodProject '.env'
        Join-Path $goodProject '.yarnrc.yml'
        Join-Path $goodProject 'node_modules\ignored.js'
        Join-Path $goodProject 'logs\private.js'
    )
    Write-Utf8TestText -Path $goodFiles[0] -Text "export const 文本 = '正常';`n"
    Write-Utf8TestText -Path $goodFiles[1] -Text "Write-Output 'ok'`r`n"
    Write-Utf8TestText -Path $goodFiles[2] -Text ('TOKEN={0}' -f $secretMarker)
    Write-Utf8TestText -Path $goodFiles[3] -Text ('npmAuthToken: {0}' -f $secretMarker)
    Write-TestBytes -Path $goodFiles[4] -Bytes ([byte[]](0x81))
    Write-Utf8TestText -Path $goodFiles[5] -Text $secretMarker

    $brokenFiles = @(
        Join-Path $brokenSource 'utf8.ts'
        Join-Path $brokenProject 'ascii.ps1'
        Join-Path $brokenProject 'bom.js'
        Join-Path $brokenProject 'mixed.ts'
        Join-Path $brokenProject 'gbk.js'
        Join-Path $brokenProject 'utf16.ps1'
        Join-Path $brokenProject 'unknown.py'
        Join-Path $brokenProject '.env.production'
        Join-Path $brokenProject 'node_modules\ignored.js'
    )
    Write-Utf8TestText -Path $brokenFiles[0] -Text "export const 文本 = '正常';`n"
    Write-Utf8TestText -Path $brokenFiles[1] -Text "Write-Output 'ok'`r`n"
    Write-TestBytes -Path $brokenFiles[2] -Bytes (
        Join-EncodingBytes -Encoding $utf8Bom -Text "const value = 1;`n" -WithPreamble
    )
    Write-Utf8TestText -Path $brokenFiles[3] -Text "first`r`nsecond`n"
    Write-TestBytes -Path $brokenFiles[4] -Bytes $gbk.GetBytes("中文`r`n")
    Write-TestBytes -Path $brokenFiles[5] -Bytes (
        Join-EncodingBytes -Encoding ([Text.UnicodeEncoding]::new($false, $true, $true)) `
            -Text "Write-Output '中文'`n" -WithPreamble
    )
    Write-TestBytes -Path $brokenFiles[6] -Bytes ([byte[]](0x81))
    Write-Utf8TestText -Path $brokenFiles[7] -Text ('TOKEN={0}' -f $secretMarker)
    Write-TestBytes -Path $brokenFiles[8] -Bytes ([byte[]](0x81))

    $oversizedFile = Join-Path $oversizedProject 'large.ts'
    Write-TestBytes -Path $oversizedFile -Bytes ([byte[]]::new(2097153))

    $outsideFile = Join-Path $outsideRoot 'outside.js'
    Write-Utf8TestText -Path $outsideFile -Text $outsideMarker
    $null = New-Item -ItemType Junction -Path $goodJunction -Target $outsideRoot
    $null = New-Item -ItemType Junction -Path $brokenJunction -Target $outsideRoot

    $trackedPaths = @($goodFiles + $brokenFiles + @($oversizedFile, $outsideFile))
    $beforeSnapshot = Get-ExplicitFileSnapshot -Paths $trackedPaths

    $goodRun = Invoke-EncodingDiagnosticProcess -TargetPath $goodProject -OutputFormat 'Json'
    $brokenRun = Invoke-EncodingDiagnosticProcess -TargetPath $brokenProject -OutputFormat 'Json'
    $repeatRun = Invoke-EncodingDiagnosticProcess -TargetPath $brokenProject -OutputFormat 'Json'
    $oversizedRun = Invoke-EncodingDiagnosticProcess -TargetPath $oversizedProject -OutputFormat 'Json'
    $textRun = Invoke-EncodingDiagnosticProcess -TargetPath $brokenProject -OutputFormat 'Text'

    Assert-EncodingTest -Condition ($goodRun.exitCode -eq 0) `
        -Message 'Clean encoding fixture did not exit 0'
    Assert-EncodingTest -Condition ($brokenRun.exitCode -eq 1) `
        -Message 'Broken encoding fixture did not enter HOLD'
    Assert-EncodingTest -Condition ($repeatRun.exitCode -eq 1) `
        -Message 'Repeated broken encoding fixture did not remain deterministic'
    Assert-EncodingTest -Condition ($oversizedRun.exitCode -eq 0) `
        -Message 'Oversized text fixture should warn without reading or entering HOLD'
    Assert-EncodingTest -Condition ($textRun.exitCode -eq 1) `
        -Message 'Text report did not preserve HOLD for broken encoding fixture'
    Assert-EncodingTest -Condition ([string]::IsNullOrWhiteSpace($goodRun.stderr)) `
        -Message 'Clean encoding fixture wrote stderr'
    Assert-EncodingTest -Condition ([string]::IsNullOrWhiteSpace($brokenRun.stderr)) `
        -Message 'Broken encoding fixture wrote stderr'

    $goodReport = $goodRun.stdout | ConvertFrom-Json -Depth 50
    $brokenReport = $brokenRun.stdout | ConvertFrom-Json -Depth 50
    $repeatReport = $repeatRun.stdout | ConvertFrom-Json -Depth 50
    $oversizedReport = $oversizedRun.stdout | ConvertFrom-Json -Depth 50
    Assert-EncodingTest -Condition (
        Test-Json -Json $goodRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Clean encoding report failed schema validation'
    Assert-EncodingTest -Condition (
        Test-Json -Json $brokenRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Broken encoding report failed schema validation'
    Assert-EncodingTest -Condition (
        Test-Json -Json $oversizedRun.stdout -SchemaFile $reportSchema -ErrorAction SilentlyContinue
    ) -Message 'Oversized text report failed schema validation'

    Assert-EncodingTest -Condition (
        $goodReport.fileAnalysis.status -eq 'COMPLETE' -and
        $goodReport.fileAnalysis.analyzedFileCount -eq 2 -and
        $goodReport.fileAnalysis.encodingCounts.UTF8_NO_BOM -eq 1 -and
        $goodReport.fileAnalysis.encodingCounts.ASCII -eq 1 -and
        $goodReport.fileAnalysis.lineEndingCounts.LF -eq 1 -and
        $goodReport.fileAnalysis.lineEndingCounts.CRLF -eq 1 -and
        $goodReport.fileAnalysis.nonAsciiPathCount -eq 1 -and
        $goodReport.fileAnalysis.sensitiveFileSkippedCount -eq 2 -and
        $goodReport.fileAnalysis.reparsePointSkippedCount -eq 1 -and
        $goodReport.fileAnalysis.issueFileCount -eq 0
    ) -Message 'Clean fixture aggregates are incorrect or excluded content was scanned'

    $brokenCodes = @($brokenReport.findings | ForEach-Object code)
    foreach ($requiredCode in @(
        'ENCODING.UTF8_BOM_PRESENT',
        'ENCODING.NON_UTF8_TEXT',
        'ENCODING.UNKNOWN_TEXT_BYTES',
        'ENCODING.MIXED_LINE_ENDINGS',
        'ENCODING.REPARSE_SKIPPED'
    )) {
        Assert-EncodingTest -Condition ($requiredCode -in $brokenCodes) `
            -Message ('Broken fixture did not produce {0}' -f $requiredCode)
    }
    Assert-EncodingTest -Condition (
        $brokenReport.resultCode -eq 'ISSUES_FOUND' -and
        $brokenReport.summary.overallDisposition -eq 'HOLD' -and
        $brokenReport.fileAnalysis.status -eq 'COMPLETE' -and
        $brokenReport.fileAnalysis.candidateFileCount -eq 7 -and
        $brokenReport.fileAnalysis.analyzedFileCount -eq 7 -and
        $brokenReport.fileAnalysis.encodingCounts.UTF8_NO_BOM -eq 1 -and
        $brokenReport.fileAnalysis.encodingCounts.ASCII -eq 2 -and
        $brokenReport.fileAnalysis.encodingCounts.UTF8_BOM -eq 1 -and
        $brokenReport.fileAnalysis.encodingCounts.GBK_COMPATIBLE -eq 1 -and
        $brokenReport.fileAnalysis.encodingCounts.UTF16LE_BOM -eq 1 -and
        $brokenReport.fileAnalysis.encodingCounts.UNKNOWN_OR_BINARY -eq 1 -and
        $brokenReport.fileAnalysis.lineEndingCounts.MIXED -eq 1 -and
        $brokenReport.fileAnalysis.issueFileCount -eq 5 -and
        $brokenReport.fileAnalysis.issuesIncludedCount -eq 5 -and
        $brokenReport.fileAnalysis.sensitiveFileSkippedCount -eq 1 -and
        $brokenReport.fileAnalysis.reparsePointSkippedCount -eq 1
    ) -Message 'Broken fixture classifications or safety counters are incorrect'
    Assert-EncodingTest -Condition (
        $brokenReport.fileAnalysis.aggregateManifestHash -eq `
            $repeatReport.fileAnalysis.aggregateManifestHash
    ) -Message 'Repeated scan changed the aggregate file identity without file changes'
    $oversizedIssue = @($oversizedReport.fileAnalysis.issues) | Select-Object -First 1
    Assert-EncodingTest -Condition (
        $oversizedReport.fileAnalysis.status -eq 'PARTIAL' -and
        $oversizedReport.fileAnalysis.candidateFileCount -eq 1 -and
        $oversizedReport.fileAnalysis.analyzedFileCount -eq 0 -and
        $oversizedReport.fileAnalysis.oversizedFileSkippedCount -eq 1 -and
        @($oversizedReport.findings.code) -contains 'ENCODING.TEXT_FILE_TOO_LARGE' -and
        $null -ne $oversizedIssue -and
        $null -eq $oversizedIssue.contentHash -and
        $oversizedIssue.encoding -eq 'NOT_ANALYZED'
    ) -Message 'Oversized text candidate was read or not reported as a partial scan'

    $issueWithRawPath = Copy-EncodingJsonValue -Value $brokenReport
    $issueWithRawPath.fileAnalysis.issues[0] | Add-Member -NotePropertyName rawPath `
        -NotePropertyValue 'src/private.ts'
    Assert-EncodingTest -Condition (
        -not (Test-Json -Json ($issueWithRawPath | ConvertTo-Json -Depth 50 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted a raw file path in an issue record'

    $contentEmitted = Copy-EncodingJsonValue -Value $brokenReport
    $contentEmitted.safety.fileContentEmitted = $true
    Assert-EncodingTest -Condition (
        -not (Test-Json -Json ($contentEmitted | ConvertTo-Json -Depth 50 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted fileContentEmitted=true'

    $missingAnalysis = Copy-EncodingJsonValue -Value $brokenReport
    $missingAnalysis.PSObject.Properties.Remove('fileAnalysis')
    Assert-EncodingTest -Condition (
        -not (Test-Json -Json ($missingAnalysis | ConvertTo-Json -Depth 50 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted a report without fileAnalysis'

    $wrongPolicy = Copy-EncodingJsonValue -Value $brokenReport
    $wrongPolicy.fileAnalysis.scanPolicy = 'READ_EVERYTHING'
    Assert-EncodingTest -Condition (
        -not (Test-Json -Json ($wrongPolicy | ConvertTo-Json -Depth 50 -Compress) `
            -SchemaFile $reportSchema -ErrorAction SilentlyContinue)
    ) -Message 'Report schema accepted a non-allowlisted scan policy'

    foreach ($rawMarker in @(
        $secretMarker,
        $outsideMarker,
        $goodProject,
        $brokenProject,
        'utf16.ps1',
        'mixed.ts',
        'outside.js'
    )) {
        Assert-EncodingTest -Condition (-not $brokenRun.stdout.Contains($rawMarker)) `
            -Message ('JSON report leaked content or path marker: {0}' -f $rawMarker)
        Assert-EncodingTest -Condition (-not $textRun.stdout.Contains($rawMarker)) `
            -Message ('Text report leaked content or path marker: {0}' -f $rawMarker)
    }
    Assert-EncodingTest -Condition (
        $textRun.stdout.Contains('文件编码') -and
        $textRun.stdout.Contains('非 UTF-8') -and
        $textRun.stdout.Contains('敏感文件跳过') -and
        $textRun.stdout.Contains('报告不含源码正文')
    ) -Message 'Text report omitted the D2 plain-language summary or safety receipt'

    $afterSnapshot = Get-ExplicitFileSnapshot -Paths $trackedPaths
    Assert-EncodingTest -Condition (
        Test-ExplicitSnapshotsEqual -Before $beforeSnapshot -After $afterSnapshot
    ) -Message 'D2 diagnostic changed a fixture or a junction target'
}
finally {
    foreach ($junction in @($goodJunction, $brokenJunction)) {
        if (Test-Path -LiteralPath $junction) {
            $junctionItem = Get-Item -LiteralPath $junction -Force
            if (($junctionItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                throw 'Refusing to remove a test path that is no longer a junction'
            }
            Remove-Item -LiteralPath $junction -Force
        }
    }
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot)
        $expectedPrefix = $tempParent + [System.IO.Path]::DirectorySeparatorChar
        $leafName = [System.IO.Path]::GetFileName($resolvedTestRoot)
        if (
            -not $resolvedTestRoot.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
            -not $leafName.StartsWith('makerguard-d2-test-', [System.StringComparison]::Ordinal)
        ) {
            throw 'Refusing to clean a D2 test path outside the validated temporary root'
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
    fixtureCount = 3
    encodingClassificationCaseCount = $classificationCases.Count
    schemaMutationCount = 4
    reportFormats = @('JSON', 'TEXT')
    targetMutationCount = 0
    sensitiveContentLeakCount = 0
} | ConvertTo-Json -Depth 8
exit 0
