Set-StrictMode -Version Latest

function Add-MakerGuardShellIssueRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Issues,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$IssueKeys,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$IssueFileRefs,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$FindingCodes,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Counters,
        [Parameter(Mandatory)][string]$FileRef,
        [Parameter(Mandatory)][string]$Extension,
        [Parameter(Mandatory)][string]$Code,
        [Parameter(Mandatory)][ValidateSet('ERROR', 'WARNING', 'INFO')][string]$Severity,
        [Parameter(Mandatory)][ValidateRange(1, 2147483647)][int]$Line,
        [Parameter(Mandatory)][ValidateRange(1, 2147483647)][int]$Column,
        [Parameter(Mandatory)][ValidateRange(0, 2147483647)][int]$StartOffset,
        [Parameter(Mandatory)][ValidateRange(0, 2147483647)][int]$EndOffset,
        [Parameter(Mandatory)][ValidateRange(1, 10000)][int]$MaxIncludedIssues
    )

    $key = '{0}|{1}|{2}|{3}' -f $FileRef, $Code, $Line, $Column
    if (-not $IssueKeys.Add($key)) {
        return
    }
    $Counters['issueCount'] = [int]$Counters['issueCount'] + 1
    [void]$IssueFileRefs.Add($FileRef)
    [void]$FindingCodes.Add($Code)
    if ($Issues.Count -ge $MaxIncludedIssues) {
        return
    }

    $extentFingerprint = Get-MakerGuardSha256Text -Text (
        '{0}|{1}|{2}|{3}' -f $FileRef, $StartOffset, $EndOffset, $Code
    )
    [void]$Issues.Add([pscustomobject][ordered]@{
        fileRef = $FileRef
        extension = $Extension
        line = $Line
        column = $Column
        code = $Code
        severity = $Severity
        extentFingerprint = $extentFingerprint
    })
}

function Get-MakerGuardCommandBaseName {
    [CmdletBinding()]
    param([AllowNull()][string]$CommandName)

    if ([string]::IsNullOrWhiteSpace($CommandName)) {
        return $null
    }
    $leaf = [System.IO.Path]::GetFileName($CommandName.Replace('/', '\'))
    $withoutExtension = [System.IO.Path]::GetFileNameWithoutExtension($leaf)
    return $withoutExtension.ToLowerInvariant()
}

function Test-MakerGuardDynamicAstExpression {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast)

    if ($Ast -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
        return $false
    }
    if ($Ast -is [System.Management.Automation.Language.ConstantExpressionAst]) {
        return $false
    }
    if ($Ast -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
        return $false
    }
    if ($Ast -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
        return @($Ast.NestedExpressions).Count -gt 0
    }
    return $true
}

function Test-MakerGuardFullCommandStringExpression {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast)

    if ($Ast -is [System.Management.Automation.Language.BinaryExpressionAst]) {
        return $true
    }
    if (
        $Ast -is [System.Management.Automation.Language.ParenExpressionAst] -or
        $Ast -is [System.Management.Automation.Language.SubExpressionAst]
    ) {
        $nestedExpressions = @($Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.BinaryExpressionAst] -or
            $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
            $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
        }, $true))
        foreach ($nestedExpression in $nestedExpressions) {
            if ($nestedExpression -is [System.Management.Automation.Language.BinaryExpressionAst]) {
                return $true
            }
            if (Test-MakerGuardFullCommandStringExpression -Ast $nestedExpression) {
                return $true
            }
        }
        return $false
    }
    if (
        $Ast -isnot [System.Management.Automation.Language.StringConstantExpressionAst] -and
        $Ast -isnot [System.Management.Automation.Language.ExpandableStringExpressionAst]
    ) {
        return $false
    }

    $value = [string]$Ast.Value
    return (
        $value -match '[;&|<>]' -or
        $value -match '(?i)\.(exe|com|cmd|bat|ps1)\s+\S' -or
        $value -match '^\S+\s+--?[A-Za-z0-9]' -or
        $value -match '^\S+\s+/[A-Za-z0-9]'
    )
}

function Test-MakerGuardManualArgumentQuoting {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast)

    if (
        $Ast -isnot [System.Management.Automation.Language.StringConstantExpressionAst] -and
        $Ast -isnot [System.Management.Automation.Language.ExpandableStringExpressionAst]
    ) {
        return $false
    }
    $value = [string]$Ast.Value
    if ($value.Length -ge 2) {
        if (
            ($value.StartsWith('"', [System.StringComparison]::Ordinal) -and
                $value.EndsWith('"', [System.StringComparison]::Ordinal)) -or
            ($value.StartsWith("'", [System.StringComparison]::Ordinal) -and
                $value.EndsWith("'", [System.StringComparison]::Ordinal))
        ) {
            return $true
        }
    }
    return $value.Contains('\"', [System.StringComparison]::Ordinal)
}

function Test-MakerGuardLikelyNativeCommand {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$CommandName,
        [Parameter(Mandatory)][System.Management.Automation.Language.TokenKind]$InvocationOperator
    )

    if ($InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand) {
        return $true
    }
    if ([string]::IsNullOrWhiteSpace($CommandName)) {
        return $false
    }
    if ($CommandName -match '(?i)\.(exe|com|cmd|bat)$') {
        return $true
    }
    $baseName = Get-MakerGuardCommandBaseName -CommandName $CommandName
    return $baseName -in @(
        'git', 'node', 'npm', 'npx', 'python', 'py', 'java', 'docker', 'wsl',
        'curl', 'tar', 'ssh', 'scp', 'gh', 'dotnet', 'cargo', 'rustc', 'go',
        'pwsh', 'powershell', 'cmd', 'bash', 'sh'
    )
}

function Get-MakerGuardAstScopeKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Management.Automation.Language.Ast]$Ast)

    $current = $Ast.Parent
    while ($null -ne $current) {
        if (
            $current -is [System.Management.Automation.Language.StatementBlockAst] -or
            $current -is [System.Management.Automation.Language.NamedBlockAst]
        ) {
            return '{0}:{1}:{2}' -f (
                $current.GetType().Name,
                $current.Extent.StartOffset,
                $current.Extent.EndOffset
            )
        }
        $current = $current.Parent
    }
    return 'ROOT:0:0'
}

function Get-MakerGuardAssignmentValueAst {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.AssignmentStatementAst]$Assignment
    )

    if ($Assignment.Right -is [System.Management.Automation.Language.CommandExpressionAst]) {
        return $Assignment.Right.Expression
    }
    return $Assignment.Right
}

function Get-MakerGuardShellFindingDefinition {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Code)

    switch ($Code) {
        'SHELL.POWERSHELL_PARSE_ERROR' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = 'PowerShell 文件存在语法错误'; Explanation = 'PowerShell AST 解析器无法可靠理解至少一个文件，因此后续引号和参数结论不完整。'; SafeAction = '根据报告中的文件标识或本地相对路径和行列号修复语法，再重新诊断。'; Evidence = 'POWERSHELL_PARSE_ERROR' }
        }
        'SHELL.INVOKE_EXPRESSION' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = '发现 Invoke-Expression 动态执行'; Explanation = '字符串会在运行时再次被当成 PowerShell 代码解析，静态检查无法证明变量展开、引号和副作用。'; SafeAction = '改为直接调用目标命令，并用字符串数组逐项传递参数。'; Evidence = 'DYNAMIC_EVAL_DETECTED' }
        }
        'SHELL.COMMAND_STRING_EXECUTION' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = '把整条命令字符串交给调用运算符'; Explanation = '调用运算符需要“可执行文件”和“参数”分开；拼成一整条字符串会导致路径、空格和引号含义错误。'; SafeAction = '把可执行文件保存为单独值，把参数保存为数组，再使用 & $tool @toolArgs。'; Evidence = 'FULL_COMMAND_STRING_DETECTED' }
        }
        'SHELL.DYNAMIC_NESTED_COMMAND' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = '嵌套 shell 命令正文包含动态展开'; Explanation = '命令正文会经过两层或更多解析器，变量、反斜杠和引号可能在不同层被重复解释。'; SafeAction = '优先直接调用目标程序；确需嵌套时使用脚本文件并把动态值作为独立参数传入。'; Evidence = 'DYNAMIC_NESTED_COMMAND_DETECTED' }
        }
        'SHELL.OPAQUE_ENCODED_COMMAND' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = '发现不透明的 EncodedCommand'; Explanation = '编码后的 PowerShell 命令无法在当前静态边界内核对实际引号、参数和副作用。'; SafeAction = '改用可审阅的脚本文件和独立参数；不要在项目自动化中隐藏命令正文。'; Evidence = 'OPAQUE_ENCODED_COMMAND_DETECTED' }
        }
        'SHELL.NESTED_COMMAND_MISSING_PAYLOAD' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = '嵌套 shell 选项缺少命令正文'; Explanation = '检测到 -Command、/c 或 -c，但后面没有可解析的命令参数。'; SafeAction = '核对目标 shell 的参数顺序，并优先改为直接程序调用。'; Evidence = 'NESTED_COMMAND_PAYLOAD_MISSING' }
        }
        'SHELL.START_PROCESS_ARGUMENTLIST' {
            return [pscustomobject]@{ Severity = 'WARNING'; Title = 'Start-Process 使用了 ArgumentList'; Explanation = 'ArgumentList 最终会重组成命令行字符串，数组边界并不等同于原生 argv，复杂空格和引号容易改变含义。'; SafeAction = '无需独立窗口或凭据时，优先使用 & $tool @toolArgs 直接调用。'; Evidence = 'START_PROCESS_ARGUMENTLIST_DETECTED' }
        }
        'SHELL.NESTED_COMMAND_STRING' {
            return [pscustomobject]@{ Severity = 'WARNING'; Title = '发现静态嵌套 shell 命令字符串'; Explanation = '即使正文是常量，它仍会经过第二层 shell 解析，维护时很容易引入转义差异。'; SafeAction = '优先改成脚本文件或直接调用；保留时为每层解析器增加针对性测试。'; Evidence = 'STATIC_NESTED_COMMAND_DETECTED' }
        }
        'SHELL.MANUAL_ARGUMENT_QUOTING' {
            return [pscustomobject]@{ Severity = 'WARNING'; Title = '参数值中手工包入了引号'; Explanation = 'PowerShell 已负责参数边界；额外把引号字符塞进值里，目标程序可能收到多余引号或反斜杠。'; SafeAction = '把原始值作为数组中的一个元素传递，并用 argv 回显程序核对真实参数。'; Evidence = 'MANUAL_ARGUMENT_QUOTING_DETECTED' }
        }
        'SHELL.STOP_PARSING_TOKEN' {
            return [pscustomobject]@{ Severity = 'WARNING'; Title = '使用了 PowerShell 停止解析符 --%'; Explanation = '--% 会改变后续字符的解释方式，并限制变量展开；跨 PowerShell 版本或迁移命令时容易产生误解。'; SafeAction = '优先使用参数数组；如必须保留 --%，为真实 argv 建立固定回归测试。'; Evidence = 'STOP_PARSING_TOKEN_DETECTED' }
        }
        'SHELL.FILE_TOO_LARGE' {
            return [pscustomobject]@{ Severity = 'WARNING'; Title = 'PowerShell 文件超过 AST 读取预算'; Explanation = '超过 1 MiB 的脚本没有读取或解析，因此当前结果不覆盖该文件。'; SafeAction = '确认它不是生成文件或私密数据后，再授权单文件检查。'; Evidence = 'POWERSHELL_FILE_TOO_LARGE' }
        }
        'SHELL.UNSUPPORTED_ENCODING_SKIPPED' {
            return [pscustomobject]@{ Severity = 'WARNING'; Title = '非 UTF-8 PowerShell 文件未做 AST 分析'; Explanation = 'D3 只解析 ASCII 或 UTF-8 文件，避免在编码不确定时把错误文本交给语法解析器。'; SafeAction = '先处理 D2 编码阻断项，再重新运行 D3。'; Evidence = 'POWERSHELL_ENCODING_UNSUPPORTED' }
        }
        'SHELL.REPARSE_SKIPPED' {
            return [pscustomobject]@{ Severity = 'INFO'; Title = 'D3 已跳过重解析点'; Explanation = 'PowerShell 语义扫描没有跟随符号链接或 junction，因此不会越过项目目录读取脚本。'; SafeAction = '如需检查链接目标，请把目标作为独立本地项目明确指定。'; Evidence = 'SHELL_REPARSE_NOT_FOLLOWED' }
        }
        'SHELL.ACCESS_SKIPPED' {
            return [pscustomobject]@{ Severity = 'WARNING'; Title = '部分 PowerShell 文件或目录无法读取'; Explanation = 'D3 没有提权或输出原始异常；当前 AST 覆盖范围不完整。'; SafeAction = '核对文件权限和占用状态后重新运行。'; Evidence = 'SHELL_READ_ACCESS_UNAVAILABLE' }
        }
        'SHELL.FILE_LIMIT_REACHED' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = 'PowerShell 候选文件超过预算'; Explanation = '超过 2,000 个脚本候选后扫描已停止，当前结论不能代表整个项目。'; SafeAction = '排除生成目录或缩小项目范围后重新运行。'; Evidence = 'SHELL_FILE_LIMIT_REACHED' }
        }
        'SHELL.TOTAL_BYTE_LIMIT_REACHED' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = 'PowerShell AST 总读取量超过预算'; Explanation = '达到 32 MiB 总读取上限前扫描已停止，当前结论不完整。'; SafeAction = '排除大文件或缩小项目范围后重新运行。'; Evidence = 'SHELL_TOTAL_BYTE_LIMIT_REACHED' }
        }
        'SHELL.AST_NODE_LIMIT_REACHED' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = 'PowerShell AST 节点数超过预算'; Explanation = '累计语法节点超过 250,000 后停止语义规则，避免异常复杂脚本耗尽资源。'; SafeAction = '拆分或单独审阅超复杂脚本，再重新运行。'; Evidence = 'SHELL_AST_NODE_LIMIT_REACHED' }
        }
        'SHELL.DIRECTORY_LIMIT_REACHED' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = 'D3 目录遍历超过预算'; Explanation = '遍历超过 5,000 个目录后已停止，当前结论不完整。'; SafeAction = '排除生成、缓存或数据目录后重新运行。'; Evidence = 'SHELL_DIRECTORY_LIMIT_REACHED' }
        }
        'SHELL.ENTRY_LIMIT_REACHED' {
            return [pscustomobject]@{ Severity = 'ERROR'; Title = 'D3 文件系统条目超过预算'; Explanation = '枚举达到 50,000 个文件或目录条目后已停止，当前结论不完整。'; SafeAction = '排除生成、缓存或数据目录后重新运行。'; Evidence = 'SHELL_ENTRY_LIMIT_REACHED' }
        }
        default {
            throw 'UNKNOWN_SHELL_FINDING_CODE'
        }
    }
}

function Get-MakerGuardPowerShellSemanticsProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [switch]$IncludeLocalPathMap
    )

    $maxCandidateFiles = 2000
    $maxFileBytes = 1MB
    $maxTotalBytes = 32MB
    $maxAstNodes = 250000
    $maxIncludedIssues = 200
    $maxDirectories = 5000
    $maxFilesystemEntries = 50000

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

    $issues = [System.Collections.Generic.List[object]]::new()
    $issueKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $issueFileRefs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $findingCodes = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $manifestEntries = [System.Collections.Generic.List[string]]::new()
    $localPathByFileRef = [ordered]@{}
    $counters = [ordered]@{ issueCount = 0 }
    $quoteCounts = [ordered]@{
        bareWord = 0
        singleQuoted = 0
        doubleQuoted = 0
        singleQuotedHereString = 0
        doubleQuotedHereString = 0
    }
    $invocationCounts = [ordered]@{
        callOperator = 0
        splattedArgument = 0
        dynamicCommandTarget = 0
        startProcess = 0
        nestedShell = 0
        invokeExpression = 0
        stopParsingToken = 0
    }

    $directoryCount = 0
    $filesystemEntryCount = 0
    $candidateFileCount = 0
    $parseAttemptedFileCount = 0
    $parsedFileCount = 0
    $skippedFileCount = 0
    $parseErrorFileCount = 0
    $oversizedFileSkippedCount = 0
    $unsupportedEncodingSkippedCount = 0
    $reparsePointSkippedCount = 0
    $accessSkippedCount = 0
    [long]$totalBytes = 0
    [long]$astNodeCount = 0
    $fileLimitReached = $false
    $byteLimitReached = $false
    $astLimitReached = $false
    $directoryLimitReached = $false
    $entryLimitReached = $false
    $stopScan = $false

    $pendingDirectories = [System.Collections.Generic.Stack[string]]::new()
    $pendingDirectories.Push($ProjectRoot)
    while ($pendingDirectories.Count -gt 0 -and -not $stopScan) {
        $directoryPath = $pendingDirectories.Pop()
        $directoryCount++
        if ($directoryCount -gt $maxDirectories) {
            $directoryLimitReached = $true
            [void]$findingCodes.Add('SHELL.DIRECTORY_LIMIT_REACHED')
            break
        }

        try {
            $currentDirectory = Get-Item -LiteralPath $directoryPath -Force -ErrorAction Stop
            if (
                -not $currentDirectory.PSIsContainer -or
                -not (Test-MakerGuardPathWithin -Root $ProjectRoot -Candidate $currentDirectory.FullName)
            ) {
                $accessSkippedCount++
                [void]$findingCodes.Add('SHELL.ACCESS_SKIPPED')
                continue
            }
            if (($currentDirectory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $reparsePointSkippedCount++
                [void]$findingCodes.Add('SHELL.REPARSE_SKIPPED')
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
            [void]$findingCodes.Add('SHELL.ACCESS_SKIPPED')
            continue
        }

        if ($items.Count -gt $remainingEntryBudget) {
            $entryLimitReached = $true
            [void]$findingCodes.Add('SHELL.ENTRY_LIMIT_REACHED')
            $items = @($items | Select-Object -First $remainingEntryBudget)
            $stopScan = $true
        }
        $filesystemEntryCount += $items.Count

        foreach ($item in $items) {
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $reparsePointSkippedCount++
                [void]$findingCodes.Add('SHELL.REPARSE_SKIPPED')
                continue
            }
            if ($item.PSIsContainer) {
                if (-not $excludedDirectories.Contains($item.Name)) {
                    $pendingDirectories.Push($item.FullName)
                }
                continue
            }
            if (Test-MakerGuardSensitiveTextFile -FileName $item.Name) {
                continue
            }
            $extension = [System.IO.Path]::GetExtension($item.Name).ToLowerInvariant()
            if ($extension -notin @('.ps1', '.psm1', '.psd1')) {
                continue
            }

            $candidateFileCount++
            $relativePath = [System.IO.Path]::GetRelativePath($ProjectRoot, $item.FullName).Replace('\', '/')
            $fileRef = Get-MakerGuardSha256Text -Text $relativePath
            if ($IncludeLocalPathMap) {
                if (
                    $localPathByFileRef.Contains($fileRef) -and
                    [string]$localPathByFileRef[$fileRef] -cne $relativePath
                ) {
                    throw 'SHELL_FILE_REF_COLLISION'
                }
                $localPathByFileRef[$fileRef] = $relativePath
            }
            $extensionToken = $extension.TrimStart('.').ToUpperInvariant()
            if ($candidateFileCount -gt $maxCandidateFiles) {
                $fileLimitReached = $true
                $skippedFileCount++
                [void]$findingCodes.Add('SHELL.FILE_LIMIT_REACHED')
                Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                    -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                    -FileRef $fileRef -Extension $extensionToken -Code 'SHELL.FILE_LIMIT_REACHED' `
                    -Severity 'ERROR' -Line 1 -Column 1 -StartOffset 0 -EndOffset 0 `
                    -MaxIncludedIssues $maxIncludedIssues
                $stopScan = $true
                break
            }

            try {
                $currentFile = Get-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                if (
                    $currentFile.PSIsContainer -or
                    -not (Test-MakerGuardPathWithin -Root $ProjectRoot -Candidate $currentFile.FullName)
                ) {
                    throw 'FILE_IDENTITY_CHANGED'
                }
                if (($currentFile.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $reparsePointSkippedCount++
                    $skippedFileCount++
                    [void]$findingCodes.Add('SHELL.REPARSE_SKIPPED')
                    continue
                }
                [long]$fileLength = $currentFile.Length
            }
            catch {
                $accessSkippedCount++
                $skippedFileCount++
                [void]$findingCodes.Add('SHELL.ACCESS_SKIPPED')
                continue
            }

            if ($fileLength -gt $maxFileBytes) {
                $oversizedFileSkippedCount++
                $skippedFileCount++
                Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                    -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                    -FileRef $fileRef -Extension $extensionToken -Code 'SHELL.FILE_TOO_LARGE' `
                    -Severity 'WARNING' -Line 1 -Column 1 -StartOffset 0 -EndOffset 0 `
                    -MaxIncludedIssues $maxIncludedIssues
                continue
            }
            if (($totalBytes + $fileLength) -gt $maxTotalBytes) {
                $byteLimitReached = $true
                $skippedFileCount++
                Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                    -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                    -FileRef $fileRef -Extension $extensionToken `
                    -Code 'SHELL.TOTAL_BYTE_LIMIT_REACHED' -Severity 'ERROR' `
                    -Line 1 -Column 1 -StartOffset 0 -EndOffset 0 `
                    -MaxIncludedIssues $maxIncludedIssues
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
                [void]$findingCodes.Add('SHELL.ACCESS_SKIPPED')
                continue
            }
            $totalBytes += $bytes.Length
            $contentHash = Get-MakerGuardByteHash -Bytes $bytes
            [void]$manifestEntries.Add(("{0}`t{1}" -f $fileRef, $contentHash))
            $classification = Get-MakerGuardTextClassification -Bytes $bytes
            if ($classification.encoding -notin @('ASCII', 'UTF8_NO_BOM', 'UTF8_BOM')) {
                $unsupportedEncodingSkippedCount++
                $skippedFileCount++
                Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                    -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                    -FileRef $fileRef -Extension $extensionToken `
                    -Code 'SHELL.UNSUPPORTED_ENCODING_SKIPPED' -Severity 'WARNING' `
                    -Line 1 -Column 1 -StartOffset 0 -EndOffset 0 `
                    -MaxIncludedIssues $maxIncludedIssues
                continue
            }

            $parseAttemptedFileCount++
            $tokens = $null
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput(
                [string]$classification.text,
                [ref]$tokens,
                [ref]$parseErrors
            )
            $nodes = @($ast.FindAll({ param($node) $true }, $true))
            $astNodeCount += $nodes.Count
            if ($astNodeCount -gt $maxAstNodes) {
                $astLimitReached = $true
                $skippedFileCount++
                Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                    -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                    -FileRef $fileRef -Extension $extensionToken `
                    -Code 'SHELL.AST_NODE_LIMIT_REACHED' -Severity 'ERROR' `
                    -Line 1 -Column 1 -StartOffset 0 -EndOffset 0 `
                    -MaxIncludedIssues $maxIncludedIssues
                $stopScan = $true
                break
            }

            $actualParseErrors = @($parseErrors)
            if ($actualParseErrors.Count -gt 0) {
                $parseErrorFileCount++
                foreach ($parseError in $actualParseErrors) {
                    $extent = $parseError.Extent
                    Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                        -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                        -FileRef $fileRef -Extension $extensionToken `
                        -Code 'SHELL.POWERSHELL_PARSE_ERROR' -Severity 'ERROR' `
                        -Line ([Math]::Max(1, $extent.StartLineNumber)) `
                        -Column ([Math]::Max(1, $extent.StartColumnNumber)) `
                        -StartOffset ([Math]::Max(0, $extent.StartOffset)) `
                        -EndOffset ([Math]::Max(0, $extent.EndOffset)) `
                        -MaxIncludedIssues $maxIncludedIssues
                }
                continue
            }
            $parsedFileCount++

            foreach ($node in $nodes) {
                if (
                    $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                    $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
                ) {
                    switch ($node.StringConstantType.ToString()) {
                        'BareWord' { $quoteCounts.bareWord++ }
                        'SingleQuoted' { $quoteCounts.singleQuoted++ }
                        'DoubleQuoted' { $quoteCounts.doubleQuoted++ }
                        'SingleQuotedHereString' { $quoteCounts.singleQuotedHereString++ }
                        'DoubleQuotedHereString' { $quoteCounts.doubleQuotedHereString++ }
                    }
                }
            }

            foreach ($token in @($tokens)) {
                if (
                    $token.Kind -eq [System.Management.Automation.Language.TokenKind]::Generic -and
                    $token.Text -eq '--%'
                ) {
                    $invocationCounts.stopParsingToken++
                    $extent = $token.Extent
                    Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                        -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                        -FileRef $fileRef -Extension $extensionToken `
                        -Code 'SHELL.STOP_PARSING_TOKEN' -Severity 'WARNING' `
                        -Line $extent.StartLineNumber -Column $extent.StartColumnNumber `
                        -StartOffset $extent.StartOffset -EndOffset $extent.EndOffset `
                        -MaxIncludedIssues $maxIncludedIssues
                }
            }

            $assignmentRecords = [System.Collections.Generic.List[object]]::new()
            foreach ($assignment in @(
                $nodes | Where-Object {
                    $_ -is [System.Management.Automation.Language.AssignmentStatementAst]
                }
            )) {
                if ($assignment.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) {
                    continue
                }
                $assignmentValue = Get-MakerGuardAssignmentValueAst -Assignment $assignment
                [void]$assignmentRecords.Add([pscustomobject]@{
                    variableName = $assignment.Left.VariablePath.UserPath.ToLowerInvariant()
                    scopeKey = Get-MakerGuardAstScopeKey -Ast $assignment
                    startOffset = $assignment.Extent.StartOffset
                    riskyFullCommand = Test-MakerGuardFullCommandStringExpression -Ast $assignmentValue
                })
            }

            $commands = @(
                $nodes | Where-Object { $_ -is [System.Management.Automation.Language.CommandAst] }
            )
            foreach ($command in $commands) {
                $elements = @($command.CommandElements)
                if ($elements.Count -eq 0) {
                    continue
                }
                $commandName = $command.GetCommandName()
                $baseName = Get-MakerGuardCommandBaseName -CommandName $commandName
                $commandExtent = $command.Extent

                if ($command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand) {
                    $invocationCounts.callOperator++
                    $isFullCommandString = Test-MakerGuardFullCommandStringExpression -Ast $elements[0]
                    if ($elements[0] -is [System.Management.Automation.Language.VariableExpressionAst]) {
                        $invocationCounts.dynamicCommandTarget++
                        $targetVariableName = $elements[0].VariablePath.UserPath.ToLowerInvariant()
                        $targetScopeKey = Get-MakerGuardAstScopeKey -Ast $command
                        $latestAssignment = @(
                            $assignmentRecords | Where-Object {
                                $_.variableName -eq $targetVariableName -and
                                $_.scopeKey -eq $targetScopeKey -and
                                $_.startOffset -lt $commandExtent.StartOffset
                            } | Sort-Object startOffset -Descending
                        ) | Select-Object -First 1
                        if ($null -ne $latestAssignment -and $latestAssignment.riskyFullCommand) {
                            $isFullCommandString = $true
                        }
                    }
                    if ($isFullCommandString) {
                        Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                            -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                            -FileRef $fileRef -Extension $extensionToken `
                            -Code 'SHELL.COMMAND_STRING_EXECUTION' -Severity 'ERROR' `
                            -Line $commandExtent.StartLineNumber -Column $commandExtent.StartColumnNumber `
                            -StartOffset $commandExtent.StartOffset -EndOffset $commandExtent.EndOffset `
                            -MaxIncludedIssues $maxIncludedIssues
                    }
                }
                foreach ($element in $elements) {
                    if (
                        $element -is [System.Management.Automation.Language.VariableExpressionAst] -and
                        $element.Splatted
                    ) {
                        $invocationCounts.splattedArgument++
                    }
                }

                if ($baseName -in @('invoke-expression', 'iex')) {
                    $invocationCounts.invokeExpression++
                    Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                        -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                        -FileRef $fileRef -Extension $extensionToken `
                        -Code 'SHELL.INVOKE_EXPRESSION' -Severity 'ERROR' `
                        -Line $commandExtent.StartLineNumber -Column $commandExtent.StartColumnNumber `
                        -StartOffset $commandExtent.StartOffset -EndOffset $commandExtent.EndOffset `
                        -MaxIncludedIssues $maxIncludedIssues
                }

                if ($baseName -in @('start-process', 'saps')) {
                    $invocationCounts.startProcess++
                    $hasArgumentList = $false
                    foreach ($element in $elements) {
                        if (
                            $element -is [System.Management.Automation.Language.CommandParameterAst] -and
                            $element.ParameterName.Length -ge 3 -and
                            'ArgumentList'.StartsWith(
                                $element.ParameterName,
                                [System.StringComparison]::OrdinalIgnoreCase
                            )
                        ) {
                            $hasArgumentList = $true
                            break
                        }
                    }
                    if (
                        -not $hasArgumentList -and
                        $elements.Count -ge 3 -and
                        $elements[1] -isnot [System.Management.Automation.Language.CommandParameterAst] -and
                        $elements[2] -isnot [System.Management.Automation.Language.CommandParameterAst]
                    ) {
                        $hasArgumentList = $true
                    }
                    if ($hasArgumentList) {
                        Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                            -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                            -FileRef $fileRef -Extension $extensionToken `
                            -Code 'SHELL.START_PROCESS_ARGUMENTLIST' -Severity 'WARNING' `
                            -Line $commandExtent.StartLineNumber -Column $commandExtent.StartColumnNumber `
                            -StartOffset $commandExtent.StartOffset -EndOffset $commandExtent.EndOffset `
                            -MaxIncludedIssues $maxIncludedIssues
                    }
                }

                $nestedFlagIndex = -1
                $encodedCommand = $false
                if ($baseName -in @('pwsh', 'powershell', 'cmd', 'bash', 'sh', 'wsl')) {
                    for ($elementIndex = 1; $elementIndex -lt $elements.Count; $elementIndex++) {
                        $element = $elements[$elementIndex]
                        $option = if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                            $element.ParameterName.ToLowerInvariant()
                        }
                        elseif ($element -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                            ([string]$element.Value).ToLowerInvariant()
                        }
                        else {
                            $null
                        }
                        if ($baseName -in @('pwsh', 'powershell')) {
                            if ($option -in @('encodedcommand', 'enc')) {
                                $nestedFlagIndex = $elementIndex
                                $encodedCommand = $true
                                break
                            }
                            if ($option -in @('command', 'c')) {
                                $nestedFlagIndex = $elementIndex
                                break
                            }
                        }
                        elseif ($baseName -eq 'cmd' -and $option -in @('/c', '/k')) {
                            $nestedFlagIndex = $elementIndex
                            break
                        }
                        elseif ($baseName -in @('bash', 'sh', 'wsl') -and $option -eq 'c') {
                            $nestedFlagIndex = $elementIndex
                            break
                        }
                    }
                }
                if ($nestedFlagIndex -ge 0) {
                    $invocationCounts.nestedShell++
                    if ($encodedCommand) {
                        Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                            -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                            -FileRef $fileRef -Extension $extensionToken `
                            -Code 'SHELL.OPAQUE_ENCODED_COMMAND' -Severity 'ERROR' `
                            -Line $commandExtent.StartLineNumber -Column $commandExtent.StartColumnNumber `
                            -StartOffset $commandExtent.StartOffset -EndOffset $commandExtent.EndOffset `
                            -MaxIncludedIssues $maxIncludedIssues
                    }
                    elseif (($nestedFlagIndex + 1) -ge $elements.Count) {
                        Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                            -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                            -FileRef $fileRef -Extension $extensionToken `
                            -Code 'SHELL.NESTED_COMMAND_MISSING_PAYLOAD' -Severity 'ERROR' `
                            -Line $commandExtent.StartLineNumber -Column $commandExtent.StartColumnNumber `
                            -StartOffset $commandExtent.StartOffset -EndOffset $commandExtent.EndOffset `
                            -MaxIncludedIssues $maxIncludedIssues
                    }
                    else {
                        $payload = $elements[$nestedFlagIndex + 1]
                        $isDynamicPayload = Test-MakerGuardDynamicAstExpression -Ast $payload
                        Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                            -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                            -FileRef $fileRef -Extension $extensionToken `
                            -Code $(if ($isDynamicPayload) {
                                'SHELL.DYNAMIC_NESTED_COMMAND'
                            } else {
                                'SHELL.NESTED_COMMAND_STRING'
                            }) `
                            -Severity $(if ($isDynamicPayload) { 'ERROR' } else { 'WARNING' }) `
                            -Line $payload.Extent.StartLineNumber -Column $payload.Extent.StartColumnNumber `
                            -StartOffset $payload.Extent.StartOffset -EndOffset $payload.Extent.EndOffset `
                            -MaxIncludedIssues $maxIncludedIssues
                    }
                }

                $hasStopParsingToken = @(
                    $elements | Where-Object {
                        $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                        [string]$_.Value -eq '--%'
                    }
                ).Count -gt 0
                if (
                    -not $hasStopParsingToken -and
                    (Test-MakerGuardLikelyNativeCommand -CommandName $commandName `
                        -InvocationOperator $command.InvocationOperator)
                ) {
                    for ($argumentIndex = 1; $argumentIndex -lt $elements.Count; $argumentIndex++) {
                        $argument = $elements[$argumentIndex]
                        if (Test-MakerGuardManualArgumentQuoting -Ast $argument) {
                            Add-MakerGuardShellIssueRecord -Issues $issues -IssueKeys $issueKeys `
                                -IssueFileRefs $issueFileRefs -FindingCodes $findingCodes -Counters $counters `
                                -FileRef $fileRef -Extension $extensionToken `
                                -Code 'SHELL.MANUAL_ARGUMENT_QUOTING' -Severity 'WARNING' `
                                -Line $argument.Extent.StartLineNumber -Column $argument.Extent.StartColumnNumber `
                                -StartOffset $argument.Extent.StartOffset -EndOffset $argument.Extent.EndOffset `
                                -MaxIncludedIssues $maxIncludedIssues
                        }
                    }
                }
            }
        }
    }

    $findings = [System.Collections.Generic.List[object]]::new()
    foreach ($code in @($findingCodes | Sort-Object)) {
        $definition = Get-MakerGuardShellFindingDefinition -Code $code
        Add-MakerGuardFinding -Findings $findings -Code $code -Category 'SHELL_SEMANTICS' `
            -Severity $definition.Severity -Title $definition.Title `
            -Explanation $definition.Explanation -SafeAction $definition.SafeAction `
            -Evidence @($definition.Evidence)
    }

    $scanStoppedByBudget = (
        $fileLimitReached -or
        $byteLimitReached -or
        $astLimitReached -or
        $directoryLimitReached -or
        $entryLimitReached
    )
    $scanPartial = (
        $scanStoppedByBudget -or
        $oversizedFileSkippedCount -gt 0 -or
        $unsupportedEncodingSkippedCount -gt 0 -or
        $accessSkippedCount -gt 0
    )
    $sortedIssues = @(
        $issues | Sort-Object fileRef, line, column, code
    )
    $manifestText = @($manifestEntries | Sort-Object) -join "`n"
    return [pscustomobject][ordered]@{
        shellAnalysis = [pscustomobject][ordered]@{
            analysisPolicy = 'POWERSHELL_AST_STATIC_V1'
            coverage = 'HIGH_CONFIDENCE_STATIC_ONLY'
            status = if ($scanStoppedByBudget) { 'STOPPED' } elseif ($scanPartial) { 'PARTIAL' } else { 'COMPLETE' }
            limits = [pscustomobject][ordered]@{
                maxCandidateFiles = $maxCandidateFiles
                maxFileBytes = $maxFileBytes
                maxTotalBytes = $maxTotalBytes
                maxAstNodes = $maxAstNodes
                maxIncludedIssues = $maxIncludedIssues
                maxDirectories = $maxDirectories
                maxFilesystemEntries = $maxFilesystemEntries
            }
            directoryCount = $directoryCount
            filesystemEntryCount = $filesystemEntryCount
            candidateFileCount = $candidateFileCount
            parseAttemptedFileCount = $parseAttemptedFileCount
            parsedFileCount = $parsedFileCount
            skippedFileCount = $skippedFileCount
            parseErrorFileCount = $parseErrorFileCount
            oversizedFileSkippedCount = $oversizedFileSkippedCount
            unsupportedEncodingSkippedCount = $unsupportedEncodingSkippedCount
            reparsePointSkippedCount = $reparsePointSkippedCount
            accessSkippedCount = $accessSkippedCount
            totalBytes = $totalBytes
            astNodeCount = $astNodeCount
            aggregateAnalysisHash = Get-MakerGuardSha256Text -Text $manifestText
            quoteCounts = [pscustomobject]$quoteCounts
            invocationCounts = [pscustomobject]$invocationCounts
            issueFileCount = $issueFileRefs.Count
            issueCount = [int]$counters['issueCount']
            issuesIncludedCount = $sortedIssues.Count
            issues = $sortedIssues
        }
        findings = @($findings)
        localPathByFileRef = if ($IncludeLocalPathMap) { $localPathByFileRef } else { $null }
    }
}
