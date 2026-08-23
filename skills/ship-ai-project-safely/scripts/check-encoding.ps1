Set-StrictMode -Version Latest

function Test-MakerGuardSensitiveTextFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FileName)

    $name = $FileName.ToLowerInvariant()
    $extension = [System.IO.Path]::GetExtension($name)
    if ($name -eq '.env' -or $name.StartsWith('.env.', [System.StringComparison]::Ordinal)) {
        return $true
    }
    if ($extension -in @(
        '.pem', '.key', '.pfx', '.p12', '.crt', '.cer', '.der', '.jks', '.keystore',
        '.ovpn', '.kdbx', '.sqlite', '.sqlite3', '.db', '.log', '.bak', '.backup', '.dump'
    )) {
        return $true
    }
    if ($name -in @('id_rsa', 'id_dsa', 'id_ecdsa', 'id_ed25519')) {
        return $true
    }
    if ($name -in @(
        '.yarnrc.yml', '.yarnrc.yaml', '.pypirc', 'pip.conf', 'settings.xml',
        'gradle.properties', 'local.properties', 'keystore.properties', 'nuget.config'
    )) {
        return $true
    }
    return $name -match '(^|[._-])(secret|secrets|credential|credentials|token|tokens|password|passwd|auth|private[-_]?key|service[-_]?account)([._-]|$)'
}

function Test-MakerGuardTextCandidate {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FileName)

    $extension = [System.IO.Path]::GetExtension($FileName).ToLowerInvariant()
    if ($extension -in @(
        '.json', '.jsonc', '.js', '.mjs', '.cjs', '.ts', '.tsx', '.jsx',
        '.ps1', '.psm1', '.psd1', '.css', '.scss', '.html', '.htm',
        '.yaml', '.yml', '.toml', '.xml', '.properties', '.gradle', '.kts',
        '.java', '.kt', '.py', '.sh', '.cmd', '.bat', '.vue', '.svelte'
    )) {
        return $true
    }

    return $FileName.ToLowerInvariant() -in @(
        'dockerfile', 'makefile', 'procfile', '.gitignore', '.gitattributes', '.editorconfig'
    )
}

function Get-MakerGuardSafeExtensionToken {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FileName)

    $extension = [System.IO.Path]::GetExtension($FileName)
    if ([string]::IsNullOrWhiteSpace($extension)) {
        return 'NO_EXTENSION'
    }
    return $extension.TrimStart('.').ToUpperInvariant()
}

function Get-MakerGuardByteHash {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    return [Convert]::ToHexString(
        [System.Security.Cryptography.SHA256]::HashData($Bytes)
    ).ToLowerInvariant()
}

function Test-MakerGuardByteArraysEqual {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Left,
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Right
    )

    if ($Left.Length -ne $Right.Length) {
        return $false
    }
    for ($index = 0; $index -lt $Left.Length; $index++) {
        if ($Left[$index] -ne $Right[$index]) {
            return $false
        }
    }
    return $true
}

function Read-MakerGuardBoundedBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(0, 2147483647)][int]$ExpectedLength
    )

    $stream = [System.IO.FileStream]::new(
        $Path,
        [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read,
        [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete,
        4096,
        [System.IO.FileOptions]::SequentialScan
    )
    try {
        if ($stream.Length -ne $ExpectedLength) {
            throw 'FILE_LENGTH_CHANGED_DURING_SCAN'
        }
        $bytes = [byte[]]::new($ExpectedLength)
        $offset = 0
        while ($offset -lt $ExpectedLength) {
            $readCount = $stream.Read($bytes, $offset, $ExpectedLength - $offset)
            if ($readCount -eq 0) {
                throw 'UNEXPECTED_END_OF_FILE'
            }
            $offset += $readCount
        }
        return ,$bytes
    }
    finally {
        $stream.Dispose()
    }
}

function Get-MakerGuardLineEndingKind {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $crlfCount = [regex]::Matches($Text, "`r`n").Count
    $withoutCrLf = $Text.Replace("`r`n", '')
    $lfCount = [regex]::Matches($withoutCrLf, "`n").Count
    $crCount = [regex]::Matches($withoutCrLf, "`r").Count
    $kinds = @(
        if ($crlfCount -gt 0) { 'CRLF' }
        if ($lfCount -gt 0) { 'LF' }
        if ($crCount -gt 0) { 'CR' }
    )
    if ($kinds.Count -eq 0) {
        return 'NONE'
    }
    if ($kinds.Count -gt 1) {
        return 'MIXED'
    }
    return $kinds[0]
}

function Get-MakerGuardTextClassification {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    $encodingName = $null
    $decoder = $null
    $offset = 0
    if (
        $Bytes.Length -ge 4 -and
        $Bytes[0] -eq 0x00 -and $Bytes[1] -eq 0x00 -and
        $Bytes[2] -eq 0xFE -and $Bytes[3] -eq 0xFF
    ) {
        $encodingName = 'UTF32BE_BOM'
        $decoder = [System.Text.UTF32Encoding]::new($true, $false, $true)
        $offset = 4
    }
    elseif (
        $Bytes.Length -ge 4 -and
        $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE -and
        $Bytes[2] -eq 0x00 -and $Bytes[3] -eq 0x00
    ) {
        $encodingName = 'UTF32LE_BOM'
        $decoder = [System.Text.UTF32Encoding]::new($false, $false, $true)
        $offset = 4
    }
    elseif (
        $Bytes.Length -ge 3 -and
        $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    ) {
        $encodingName = 'UTF8_BOM'
        $decoder = [System.Text.UTF8Encoding]::new($false, $true)
        $offset = 3
    }
    elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        $encodingName = 'UTF16BE_BOM'
        $decoder = [System.Text.UnicodeEncoding]::new($true, $false, $true)
        $offset = 2
    }
    elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        $encodingName = 'UTF16LE_BOM'
        $decoder = [System.Text.UnicodeEncoding]::new($false, $false, $true)
        $offset = 2
    }

    if ($null -ne $decoder) {
        try {
            $text = $decoder.GetString($Bytes, $offset, $Bytes.Length - $offset)
            return [pscustomobject][ordered]@{
                encoding = $encodingName
                text = $text
                lineEnding = Get-MakerGuardLineEndingKind -Text $text
            }
        }
        catch {
            return [pscustomobject][ordered]@{
                encoding = 'UNKNOWN_OR_BINARY'
                text = $null
                lineEnding = 'NOT_ANALYZED'
            }
        }
    }

    if ($Bytes.Length -ge 4 -and ($Bytes.Length % 2) -eq 0 -and $Bytes -contains 0x00) {
        $evenZeroCount = 0
        $oddZeroCount = 0
        for ($index = 0; $index -lt $Bytes.Length; $index += 2) {
            if ($Bytes[$index] -eq 0x00) { $evenZeroCount++ }
            if ($Bytes[$index + 1] -eq 0x00) { $oddZeroCount++ }
        }
        $pairCount = $Bytes.Length / 2
        $candidate = if (
            $oddZeroCount -ge [Math]::Max(2, [Math]::Ceiling($pairCount * 0.30)) -and
            $oddZeroCount -ge ($evenZeroCount * 3)
        ) {
            [pscustomobject]@{
                Name = 'UTF16LE_NO_BOM'
                Decoder = [System.Text.UnicodeEncoding]::new($false, $false, $true)
            }
        }
        elseif (
            $evenZeroCount -ge [Math]::Max(2, [Math]::Ceiling($pairCount * 0.30)) -and
            $evenZeroCount -ge ($oddZeroCount * 3)
        ) {
            [pscustomobject]@{
                Name = 'UTF16BE_NO_BOM'
                Decoder = [System.Text.UnicodeEncoding]::new($true, $false, $true)
            }
        }
        else {
            $null
        }
        if ($null -ne $candidate) {
            try {
                $text = $candidate.Decoder.GetString($Bytes)
                return [pscustomobject][ordered]@{
                    encoding = $candidate.Name
                    text = $text
                    lineEnding = Get-MakerGuardLineEndingKind -Text $text
                }
            }
            catch {
            }
        }
        return [pscustomobject][ordered]@{
            encoding = 'UNKNOWN_OR_BINARY'
            text = $null
            lineEnding = 'NOT_ANALYZED'
        }
    }

    $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
    try {
        $text = $strictUtf8.GetString($Bytes)
        $containsNonAscii = $false
        foreach ($byte in $Bytes) {
            if ($byte -ge 0x80) {
                $containsNonAscii = $true
                break
            }
        }
        return [pscustomobject][ordered]@{
            encoding = if ($containsNonAscii) { 'UTF8_NO_BOM' } else { 'ASCII' }
            text = $text
            lineEnding = Get-MakerGuardLineEndingKind -Text $text
        }
    }
    catch {
    }

    try {
        [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
        $gbk = [System.Text.Encoding]::GetEncoding(
            936,
            [System.Text.EncoderFallback]::ExceptionFallback,
            [System.Text.DecoderFallback]::ExceptionFallback
        )
        $text = $gbk.GetString($Bytes)
        $roundTrip = $gbk.GetBytes($text)
        if (Test-MakerGuardByteArraysEqual -Left $Bytes -Right $roundTrip) {
            return [pscustomobject][ordered]@{
                encoding = 'GBK_COMPATIBLE'
                text = $text
                lineEnding = Get-MakerGuardLineEndingKind -Text $text
            }
        }
    }
    catch {
    }

    return [pscustomobject][ordered]@{
        encoding = 'UNKNOWN_OR_BINARY'
        text = $null
        lineEnding = 'NOT_ANALYZED'
    }
}

function Get-MakerGuardEncodingProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][psobject]$DiagnosticTextEnvironment
    )

    $maxCandidateFiles = 10000
    $maxFileBytes = 2MB
    $maxTotalBytes = 128MB
    $maxDirectories = 5000
    $maxFilesystemEntries = 50000
    $maxIncludedIssues = 200
    $excludedDirectories = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )
    foreach ($name in @(
        '.git', 'node_modules', '.next', 'dist', 'build', 'out', 'coverage', '.cache',
        '.turbo', '.gradle', '.idea', '.vscode', 'vendor', 'bin', 'obj', '.venv',
        'venv', '__pycache__', 'logs', 'log', 'backups', 'backup', '.data', 'database',
        'databases', 'data', 'uploads', '.aws', '.ssh', '.gnupg', '.azure', '.kube',
        'secret', 'secrets', 'credentials', 'keys', 'certs'
    )) {
        [void]$excludedDirectories.Add($name)
    }

    $findings = [System.Collections.Generic.List[object]]::new()
    $issues = [System.Collections.Generic.List[object]]::new()
    $issueFileRefs = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )
    $manifestEntries = [System.Collections.Generic.List[string]]::new()
    $encodingCounts = [ordered]@{
        ASCII = 0
        UTF8_NO_BOM = 0
        UTF8_BOM = 0
        UTF16LE_BOM = 0
        UTF16BE_BOM = 0
        UTF32LE_BOM = 0
        UTF32BE_BOM = 0
        UTF16LE_NO_BOM = 0
        UTF16BE_NO_BOM = 0
        GBK_COMPATIBLE = 0
        UNKNOWN_OR_BINARY = 0
    }
    $lineEndingCounts = [ordered]@{
        NONE = 0
        LF = 0
        CRLF = 0
        CR = 0
        MIXED = 0
    }

    $directoryCount = 0
    $filesystemEntryCount = 0
    $excludedDirectoryCount = 0
    $discoveredFileCount = 0
    $ignoredFileCount = 0
    $candidateFileCount = 0
    $analyzedFileCount = 0
    $skippedFileCount = 0
    $sensitiveFileSkippedCount = 0
    $oversizedFileSkippedCount = 0
    $reparsePointSkippedCount = 0
    $accessSkippedCount = 0
    $nonAsciiPathCount = 0
    [long]$totalBytes = 0
    $fileLimitReached = $false
    $byteLimitReached = $false
    $directoryLimitReached = $false
    $entryLimitReached = $false

    $pendingDirectories = [System.Collections.Generic.Stack[string]]::new()
    $pendingDirectories.Push($ProjectRoot)
    $stopScan = $false
    while ($pendingDirectories.Count -gt 0 -and -not $stopScan) {
        $directoryPath = $pendingDirectories.Pop()
        $directoryCount++
        if ($directoryCount -gt $maxDirectories) {
            $directoryLimitReached = $true
            break
        }

        try {
            $currentDirectory = Get-Item -LiteralPath $directoryPath -Force -ErrorAction Stop
            if (
                -not $currentDirectory.PSIsContainer -or
                -not (Test-MakerGuardPathWithin -Root $ProjectRoot -Candidate $currentDirectory.FullName)
            ) {
                $accessSkippedCount++
                continue
            }
            if (($currentDirectory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $reparsePointSkippedCount++
                continue
            }
            $remainingEntryBudget = $maxFilesystemEntries - $filesystemEntryCount
            $items = @(
                Get-ChildItem -LiteralPath $currentDirectory.FullName -Force -ErrorAction Stop |
                    Select-Object -First ($remainingEntryBudget + 1) |
                    Sort-Object Name
            )
        }
        catch {
            $accessSkippedCount++
            continue
        }

        if ($items.Count -gt $remainingEntryBudget) {
            $entryLimitReached = $true
            $items = @($items | Select-Object -First $remainingEntryBudget)
            $stopScan = $true
        }
        $filesystemEntryCount += $items.Count

        foreach ($item in $items) {
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $reparsePointSkippedCount++
                continue
            }
            if ($item.PSIsContainer) {
                if ($excludedDirectories.Contains($item.Name)) {
                    $excludedDirectoryCount++
                }
                else {
                    $pendingDirectories.Push($item.FullName)
                }
                continue
            }

            $discoveredFileCount++
            if (Test-MakerGuardSensitiveTextFile -FileName $item.Name) {
                $sensitiveFileSkippedCount++
                continue
            }
            if (-not (Test-MakerGuardTextCandidate -FileName $item.Name)) {
                $ignoredFileCount++
                continue
            }

            $candidateFileCount++
            $relativePath = [System.IO.Path]::GetRelativePath($ProjectRoot, $item.FullName).Replace('\', '/')
            $fileRef = Get-MakerGuardSha256Text -Text $relativePath
            $extensionToken = Get-MakerGuardSafeExtensionToken -FileName $item.Name
            if ($candidateFileCount -gt $maxCandidateFiles) {
                $fileLimitReached = $true
                $skippedFileCount++
                $stopScan = $true
                break
            }

            try {
                $currentFile = Get-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                if (
                    $currentFile.PSIsContainer -or
                    -not (Test-MakerGuardPathWithin -Root $ProjectRoot -Candidate $currentFile.FullName)
                ) {
                    $accessSkippedCount++
                    $skippedFileCount++
                    continue
                }
                if (($currentFile.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $reparsePointSkippedCount++
                    $skippedFileCount++
                    continue
                }
                [long]$fileLength = $currentFile.Length
            }
            catch {
                $accessSkippedCount++
                $skippedFileCount++
                continue
            }
            if ($fileLength -gt $maxFileBytes) {
                $oversizedFileSkippedCount++
                $skippedFileCount++
                [void]$issueFileRefs.Add($fileRef)
                if ($issues.Count -lt $maxIncludedIssues) {
                    [void]$issues.Add([pscustomobject][ordered]@{
                        fileRef = $fileRef
                        extension = $extensionToken
                        byteCount = $fileLength
                        contentHash = $null
                        encoding = 'NOT_ANALYZED'
                        lineEnding = 'NOT_ANALYZED'
                        severity = 'WARNING'
                        codes = @('ENCODING.TEXT_FILE_TOO_LARGE')
                    })
                }
                continue
            }
            if (($totalBytes + $fileLength) -gt $maxTotalBytes) {
                $byteLimitReached = $true
                $skippedFileCount++
                $stopScan = $true
                break
            }

            try {
                $bytes = Read-MakerGuardBoundedBytes -Path $currentFile.FullName `
                    -ExpectedLength ([int]$fileLength)
            }
            catch {
                $accessSkippedCount++
                $skippedFileCount++
                continue
            }

            $analyzedFileCount++
            $totalBytes += $bytes.Length
            if ($relativePath -match '[^\x00-\x7F]') {
                $nonAsciiPathCount++
            }
            $contentHash = Get-MakerGuardByteHash -Bytes $bytes
            [void]$manifestEntries.Add(("{0}`t{1}" -f $fileRef, $contentHash))
            $classification = Get-MakerGuardTextClassification -Bytes $bytes
            $encodingCounts[$classification.encoding]++
            if ($classification.lineEnding -ne 'NOT_ANALYZED') {
                $lineEndingCounts[$classification.lineEnding]++
            }

            $codes = [System.Collections.Generic.List[string]]::new()
            $severity = 'INFO'
            if ($classification.encoding -eq 'UTF8_BOM') {
                [void]$codes.Add('ENCODING.UTF8_BOM_PRESENT')
            }
            elseif ($classification.encoding -in @(
                'UTF16LE_BOM', 'UTF16BE_BOM', 'UTF32LE_BOM', 'UTF32BE_BOM',
                'UTF16LE_NO_BOM', 'UTF16BE_NO_BOM', 'GBK_COMPATIBLE'
            )) {
                [void]$codes.Add('ENCODING.NON_UTF8_TEXT')
                $severity = 'ERROR'
            }
            elseif ($classification.encoding -eq 'UNKNOWN_OR_BINARY') {
                [void]$codes.Add('ENCODING.UNKNOWN_TEXT_BYTES')
                $severity = 'ERROR'
            }
            if ($classification.lineEnding -eq 'MIXED') {
                [void]$codes.Add('ENCODING.MIXED_LINE_ENDINGS')
                if ($severity -eq 'INFO') { $severity = 'WARNING' }
            }
            elseif ($classification.lineEnding -eq 'CR') {
                [void]$codes.Add('ENCODING.BARE_CR_LINE_ENDINGS')
                if ($severity -eq 'INFO') { $severity = 'WARNING' }
            }

            if ($codes.Count -gt 0) {
                [void]$issueFileRefs.Add($fileRef)
                if ($issues.Count -lt $maxIncludedIssues) {
                    [void]$issues.Add([pscustomobject][ordered]@{
                        fileRef = $fileRef
                        extension = $extensionToken
                        byteCount = $fileLength
                        contentHash = $contentHash
                        encoding = $classification.encoding
                        lineEnding = $classification.lineEnding
                        severity = $severity
                        codes = @($codes)
                    })
                }
            }
        }
    }

    if ($encodingCounts.UTF8_BOM -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.UTF8_BOM_PRESENT' `
            -Category 'ENCODING' -Severity 'INFO' -Title '发现 UTF-8 BOM 文件' `
            -Explanation '文件仍属于 UTF-8，但开头带有 BOM；部分旧工具会对它有不同处理。' `
            -SafeAction '先确认目标工具要求，再决定是否统一去除 BOM；本次没有修改文件。' `
            -Evidence @('UTF8_BOM_DETECTED')
    }
    $nonUtf8Count = @(
        'UTF16LE_BOM', 'UTF16BE_BOM', 'UTF32LE_BOM', 'UTF32BE_BOM',
        'UTF16LE_NO_BOM', 'UTF16BE_NO_BOM', 'GBK_COMPATIBLE'
    ) | ForEach-Object { $encodingCounts[$_] } | Measure-Object -Sum
    if ($nonUtf8Count.Sum -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.NON_UTF8_TEXT' `
            -Category 'ENCODING' -Severity 'ERROR' -Title '发现非 UTF-8 代码或配置文件' `
            -Explanation '这些文件可能在不同编辑器、构建工具或操作系统之间出现乱码。GBK 结果表示字节可按 CP936 严格往返，不代表能证明原始作者意图。' `
            -SafeAction '先备份并逐文件人工确认内容，再在单独授权的小块中转为 UTF-8。' `
            -Evidence @('NON_UTF8_TEXT_DETECTED')
    }
    if ($encodingCounts.UNKNOWN_OR_BINARY -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.UNKNOWN_TEXT_BYTES' `
            -Category 'ENCODING' -Severity 'ERROR' -Title '文本候选文件包含无法可靠识别的字节' `
            -Explanation '文件扩展名像代码或配置，但字节既不是严格 UTF-8，也无法被安全识别为受支持文本编码。' `
            -SafeAction '用十六进制查看器或可信编辑器人工确认文件身份，不要直接批量转码。' `
            -Evidence @('UNKNOWN_TEXT_BYTES_DETECTED')
    }
    if ($lineEndingCounts.MIXED -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.MIXED_LINE_ENDINGS' `
            -Category 'ENCODING' -Severity 'WARNING' -Title '同一文件混用了换行符' `
            -Explanation '至少一个文件同时包含 CRLF、LF 或 CR 中的多种形式，容易制造无意义 diff 或脚本解析差异。' `
            -SafeAction '先按项目的 .gitattributes 或编辑器约定确认目标换行，再单独修复。' `
            -Evidence @('MIXED_LINE_ENDINGS_DETECTED')
    }
    if ($lineEndingCounts.CR -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.BARE_CR_LINE_ENDINGS' `
            -Category 'ENCODING' -Severity 'WARNING' -Title '发现单独 CR 换行' `
            -Explanation '单独 CR 是少见的旧式换行，现代工具可能把整份文件看成一行。' `
            -SafeAction '人工确认文件来源和目标平台后，再决定转成 CRLF 或 LF。' `
            -Evidence @('BARE_CR_LINE_ENDINGS_DETECTED')
    }
    if ($oversizedFileSkippedCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.TEXT_FILE_TOO_LARGE' `
            -Category 'ENCODING' -Severity 'WARNING' -Title '有文本候选文件超过单文件读取预算' `
            -Explanation '为避免大量读取，超过 2 MiB 的候选文件只记录匿名文件指纹，没有读取内容。' `
            -SafeAction '如确需检查，请先确认它不是日志、数据或生成文件，再授权单文件诊断。' `
            -Evidence @('TEXT_FILE_READ_BUDGET_EXCEEDED')
    }
    if ($reparsePointSkippedCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.REPARSE_SKIPPED' `
            -Category 'ENCODING' -Severity 'INFO' -Title '已跳过符号链接或 junction' `
            -Explanation '诊断器没有跟随重解析点，因此不会越过项目边界读取目标内容。' `
            -SafeAction '若链接目标也需要检查，请把它作为独立本地目录明确指定。' `
            -Evidence @('REPARSE_POINT_NOT_FOLLOWED')
    }
    if ($accessSkippedCount -gt 0) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.ACCESS_SKIPPED' `
            -Category 'ENCODING' -Severity 'WARNING' -Title '部分目录或文件无法只读访问' `
            -Explanation '诊断范围不完整；工具没有提权、重试写入或回显原始异常。' `
            -SafeAction '核对本机权限和文件占用后重新运行，不要为此关闭系统安全控制。' `
            -Evidence @('READ_ACCESS_UNAVAILABLE')
    }
    if ($fileLimitReached) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.SCAN_FILE_LIMIT_REACHED' `
            -Category 'ENCODING' -Severity 'ERROR' -Title '候选文件数量超过扫描预算' `
            -Explanation '超过 10,000 个文本候选文件后已停止，当前结论不能代表整个项目。' `
            -SafeAction '先排除生成目录或缩小检查目录，再重新运行。' `
            -Evidence @('SCAN_FILE_LIMIT_REACHED')
    }
    if ($byteLimitReached) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.SCAN_BYTE_LIMIT_REACHED' `
            -Category 'ENCODING' -Severity 'ERROR' -Title '文本读取总量超过扫描预算' `
            -Explanation '达到 128 MiB 总读取上限前已停止，当前结论不能代表整个项目。' `
            -SafeAction '先排除大体积生成文件或缩小检查目录，再重新运行。' `
            -Evidence @('SCAN_BYTE_LIMIT_REACHED')
    }
    if ($directoryLimitReached) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.SCAN_DIRECTORY_LIMIT_REACHED' `
            -Category 'ENCODING' -Severity 'ERROR' -Title '目录数量超过扫描预算' `
            -Explanation '遍历超过 5,000 个目录后已停止，当前结论不能代表整个项目。' `
            -SafeAction '先排除生成目录或缩小检查目录，再重新运行。' `
            -Evidence @('SCAN_DIRECTORY_LIMIT_REACHED')
    }
    if ($entryLimitReached) {
        Add-MakerGuardFinding -Findings $findings -Code 'ENCODING.SCAN_ENTRY_LIMIT_REACHED' `
            -Category 'ENCODING' -Severity 'ERROR' -Title '文件系统条目数量超过扫描预算' `
            -Explanation '枚举达到 50,000 个文件或目录条目后已停止，当前结论不能代表整个项目。' `
            -SafeAction '先排除生成、缓存或数据目录，再重新运行。' `
            -Evidence @('SCAN_ENTRY_LIMIT_REACHED')
    }

    foreach ($encodingCheck in @(
        [pscustomobject]@{ Property = 'initialConsoleInputEncoding'; Code = 'ENCODING.CONSOLE_INPUT_NOT_UTF8'; Title = '控制台输入编码不是 UTF-8'; Evidence = 'CONSOLE_INPUT_NOT_UTF8' }
        [pscustomobject]@{ Property = 'initialConsoleOutputEncoding'; Code = 'ENCODING.CONSOLE_OUTPUT_NOT_UTF8'; Title = '控制台输出编码不是 UTF-8'; Evidence = 'CONSOLE_OUTPUT_NOT_UTF8' }
        [pscustomobject]@{ Property = 'initialNativeOutputEncoding'; Code = 'ENCODING.NATIVE_PIPE_NOT_UTF8'; Title = 'PowerShell 原生程序管道编码不是 UTF-8'; Evidence = 'NATIVE_PIPE_NOT_UTF8' }
    )) {
        $value = [string]$DiagnosticTextEnvironment.($encodingCheck.Property)
        if ($value -ne 'utf-8') {
            Add-MakerGuardFinding -Findings $findings -Code $encodingCheck.Code `
                -Category 'ENCODING' -Severity 'WARNING' -Title $encodingCheck.Title `
                -Explanation '诊断器启动时观察到的文本编码不是 UTF-8，原生程序、管道或重定向时可能出现乱码。' `
                -SafeAction '在具体命令中显式约定 UTF-8，并核对真实字节；不要只依赖 chcp。' `
                -Evidence @($encodingCheck.Evidence)
        }
    }

    $manifestText = (@($manifestEntries | Sort-Object) -join "`n")
    $scanStoppedByBudget = (
        $fileLimitReached -or
        $byteLimitReached -or
        $directoryLimitReached -or
        $entryLimitReached
    )
    $scanPartial = $scanStoppedByBudget -or $accessSkippedCount -gt 0 -or $oversizedFileSkippedCount -gt 0
    return [pscustomobject][ordered]@{
        fileAnalysis = [pscustomobject][ordered]@{
            scanPolicy = 'SAFE_TEXT_ALLOWLIST_V1'
            status = if ($scanStoppedByBudget) { 'STOPPED' } elseif ($scanPartial) { 'PARTIAL' } else { 'COMPLETE' }
            diagnosticTextEnvironment = $DiagnosticTextEnvironment
            limits = [pscustomobject][ordered]@{
                maxCandidateFiles = $maxCandidateFiles
                maxFileBytes = $maxFileBytes
                maxTotalBytes = $maxTotalBytes
                maxDirectories = $maxDirectories
                maxFilesystemEntries = $maxFilesystemEntries
                maxIncludedIssues = $maxIncludedIssues
            }
            directoryCount = $directoryCount
            filesystemEntryCount = $filesystemEntryCount
            excludedDirectoryCount = $excludedDirectoryCount
            discoveredFileCount = $discoveredFileCount
            ignoredFileCount = $ignoredFileCount
            candidateFileCount = $candidateFileCount
            analyzedFileCount = $analyzedFileCount
            skippedFileCount = $skippedFileCount
            sensitiveFileSkippedCount = $sensitiveFileSkippedCount
            oversizedFileSkippedCount = $oversizedFileSkippedCount
            reparsePointSkippedCount = $reparsePointSkippedCount
            accessSkippedCount = $accessSkippedCount
            totalBytes = $totalBytes
            nonAsciiPathCount = $nonAsciiPathCount
            aggregateManifestHash = Get-MakerGuardSha256Text -Text $manifestText
            encodingCounts = [pscustomobject]$encodingCounts
            lineEndingCounts = [pscustomobject]$lineEndingCounts
            issueFileCount = $issueFileRefs.Count
            issuesIncludedCount = $issues.Count
            issues = @($issues)
        }
        findings = @($findings)
    }
}
