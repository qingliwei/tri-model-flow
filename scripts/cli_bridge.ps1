<#
.SYNOPSIS
    多模型协同编排 CLI 通信桥接脚本（支持 Claude Code CLI 与 Codex CLI 只读无头调用及多轮会话续接）。

.DESCRIPTION
    统一封装本机 claude 与 codex 的非交互式只读调用，解决以下核心工程问题：
    1. 物理只读锁死：Claude 仅开放并放行 Read/Glob/Grep；Codex 强制运行在 read-only 沙箱且禁止审批阻塞。
    2. 旁路桌面端慢速扩展：动态解析 ~/.codex/config.toml 中的模型与本地网关（如 magpie）配置，剥离 node_repl 等桌面 MCP 与 notify 钩子；Claude 开启 --strict-mcp-config。
    3. 零转义与防 stdin 死锁：支持将契约文档（EmbedFiles）与提示词合并为 UTF-8 无 BOM 指令文件，分别以各 CLI 最稳健的通道投喂。
    4. 会话续接：按引擎和角色保存会话，兼容旧版 sessions.json。
#>
#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("claude", "codex")]
    [string]$Engine,

    [Parameter(Mandatory = $true)]
    [string]$PromptFile,

    [Parameter(Mandatory = $true)]
    [string]$OutputFile,

    [Parameter(Mandatory = $false)]
    [string]$WorkDir = (Get-Location).Path,

    [Parameter(Mandatory = $false)]
    [string]$FlowDir = "",

    [Parameter(Mandatory = $false)]
    [ValidatePattern('^[a-zA-Z0-9_.-]+$')]
    [string]$Role = "default",

    [Parameter(Mandatory = $false)]
    [switch]$Resume,

    [Parameter(Mandatory = $false)]
    [string]$SessionId = "",

    [Parameter(Mandatory = $false)]
    [string[]]$EmbedFiles = @(),

    [Parameter(Mandatory = $false)]
    [string]$SchemaFile = "",

    [Parameter(Mandatory = $false)]
    [ValidateSet("low", "medium", "high", "xhigh")]
    [string]$ReasoningEffort = "high",

    [Parameter(Mandatory = $false)]
    [int]$TimeoutSec = 420
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

# 规范化基础路径
if (-not (Test-Path -LiteralPath $PromptFile)) {
    throw "未找到提示词文件: $PromptFile"
}
$PromptFile = (Resolve-Path -LiteralPath $PromptFile).Path
$WorkDir = (Resolve-Path -LiteralPath $WorkDir).Path

$outParent = Split-Path -Path $OutputFile -Parent
if ($outParent -and -not (Test-Path -LiteralPath $outParent)) {
    New-Item -ItemType Directory -Force -Path $outParent | Out-Null
}
if (-not [System.IO.Path]::IsPathRooted($OutputFile)) {
    $OutputFile = Join-Path (Get-Location).Path $OutputFile
}

if ([string]::IsNullOrWhiteSpace($FlowDir)) {
    $FlowDir = Split-Path -Path $OutputFile -Parent
}
if (-not (Test-Path -LiteralPath $FlowDir)) {
    New-Item -ItemType Directory -Force -Path $FlowDir | Out-Null
}
$FlowDir = (Resolve-Path -LiteralPath $FlowDir).Path

$runtimeDir = Join-Path $FlowDir ".runtime"
if (-not (Test-Path -LiteralPath $runtimeDir)) {
    New-Item -ItemType Directory -Force -Path $runtimeDir | Out-Null
}
$sessionDir = Join-Path $FlowDir 'sessions'
$sessionPath = Join-Path $sessionDir "${Engine}_$Role.json"

function Save-SessionId {
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) {
        throw "$Engine 没有返回会话 ID，无法续接 $Role。已保留本轮结果 $OutputFile。"
    }
    [void][IO.Directory]::CreateDirectory($sessionDir)
    $record = @{
        engine     = $Engine
        session_id = $Id
        updated_at = (Get-Date).ToString('o')
    } | ConvertTo-Json
    $tempPath = "$sessionPath.$([guid]::NewGuid()).tmp"
    [IO.File]::WriteAllText($tempPath, $record, $utf8NoBom)
    [IO.File]::Move($tempPath, $sessionPath, $true)
}

function Save-Result {
    param([string]$Text, [string]$Id)
    if ($SchemaFile) {
        try {
            & "$PSScriptRoot/review_gate.ps1" -Json $Text -SchemaFile $SchemaFile
        } catch {
            $reason = $_.Exception.Message
            $invalidPath = "$OutputFile.invalid.json"
            [IO.File]::WriteAllText($invalidPath, $Text, $utf8NoBom)
            $sessionStatus = if ($Id) {
                Save-SessionId -Id $Id
                '已保存会话 ID，可在同一轮续接修正。'
            } else {
                'CLI 没有返回会话 ID，无法续接。'
            }
            throw "审查报告校验失败 $reason 原始报告保存在 $invalidPath。$sessionStatus"
        }
    }
    [IO.File]::WriteAllText($OutputFile, $Text, $utf8NoBom)
    Save-SessionId -Id $Id
}

# 解析目标续接会话 ID
$activeSessionId = $SessionId
if ($Resume -and [string]::IsNullOrWhiteSpace($activeSessionId)) {
    $legacyPath = Join-Path $FlowDir 'sessions.json'
    $saved = if (Test-Path -LiteralPath $sessionPath) {
        Get-Content -LiteralPath $sessionPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } elseif (Test-Path -LiteralPath $legacyPath) {
        $legacy = Get-Content -LiteralPath $legacyPath -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
        $legacy[$Role]
    }
    if ($saved.engine -ne $Engine -or [string]::IsNullOrWhiteSpace($saved.session_id)) {
        throw "指定了 -Resume，但未找到 $Engine 角色 '$Role' 的历史 session_id。"
    }
    $activeSessionId = $saved.session_id
}

# 组装最终提示词（合并 EmbedFiles 契约文档与主提示词）
$sb = [System.Text.StringBuilder]::new()
if ($EmbedFiles -and $EmbedFiles.Count -gt 0) {
    [void]$sb.AppendLine("以下是当前任务的权威上下文契约文档，请仔细阅读并以此为准：")
    [void]$sb.AppendLine("")
    foreach ($ef in $EmbedFiles) {
        if ([string]::IsNullOrWhiteSpace($ef)) { continue }
        if (-not (Test-Path -LiteralPath $ef)) {
            throw "未找到指定的嵌入文档 (-EmbedFiles): $ef"
        }
        $efFull = (Resolve-Path -LiteralPath $ef).Path
        $efName = Split-Path -Path $efFull -Leaf
        $efContent = [System.IO.File]::ReadAllText($efFull, [System.Text.Encoding]::UTF8)
        [void]$sb.AppendLine("<context_document name=`"$efName`" path=`"$($efFull -replace '\\','/')`">")
        [void]$sb.AppendLine($efContent.TrimEnd())
        [void]$sb.AppendLine("</context_document>")
        [void]$sb.AppendLine("")
    }
}
$mainPrompt = [System.IO.File]::ReadAllText($PromptFile, [System.Text.Encoding]::UTF8)
[void]$sb.AppendLine($mainPrompt.TrimEnd())

$stamp = [guid]::NewGuid().ToString('N')
$assembledPromptFile = Join-Path $runtimeDir "${Engine}_${Role}_${stamp}_prompt.md"
[System.IO.File]::WriteAllText($assembledPromptFile, $sb.ToString(), $utf8NoBom)

# 查找 Claude 原生可执行文件
function Resolve-ClaudeExe {
    $cmd = Get-Command claude -ErrorAction SilentlyContinue
    if ($cmd) {
        $baseDir = Split-Path -Path $cmd.Source -Parent
        $nativeCandidate = Join-Path $baseDir "node_modules\@anthropic-ai\claude-code\bin\claude.exe"
        if (Test-Path -LiteralPath $nativeCandidate) {
            return $nativeCandidate
        }
        return $cmd.Source
    }
    $fallback = "C:\Program Files\nodejs\node_modules\@anthropic-ai\claude-code\bin\claude.exe"
    if (Test-Path -LiteralPath $fallback) { return $fallback }
    throw "未在本机找到 Claude Code CLI 可执行文件。"
}

# 查找 Codex 原生可执行文件
function Resolve-CodexExe {
    $cmd = Get-Command codex -ErrorAction SilentlyContinue
    $searchRoots = @()
    if ($cmd) {
        $baseDir = Split-Path -Path $cmd.Source -Parent
        $searchRoots += (Join-Path $baseDir "node_modules\@openai")
    }
    $searchRoots += "C:\Program Files\nodejs\node_modules\@openai"

    foreach ($root in ($searchRoots | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $direct = Join-Path $root "codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe"
        if (Test-Path -LiteralPath $direct) { return $direct }
        $found = Get-ChildItem -LiteralPath $root -Recurse -Filter "codex.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    throw "未在本机找到 Codex CLI 原生可执行文件 (codex.exe)。"
}

# 动态提取 ~/.codex/config.toml 中的模型与网关配置（剔除慢速桌面 MCP/Plugins/Notify）
function Get-CleanCodexConfigArgs {
    param([string]$Effort)
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME ".codex" }
    $cfgPath = Join-Path $codexHome "config.toml"
    $resArgs = [System.Collections.Generic.List[string]]::new()

    if (-not (Test-Path -LiteralPath $cfgPath)) {
        $resArgs.Add("-c"); $resArgs.Add("model_reasoning_effort=`"$Effort`"")
        $resArgs.Add("-c"); $resArgs.Add("approval_policy=`"never`"")
        return $resArgs.ToArray()
    }

    $resArgs.Add("--ignore-user-config")
    $lines = [System.IO.File]::ReadAllLines($cfgPath, [System.Text.Encoding]::UTF8)
    $currentSection = ""
    $topScalarAllowed = @("model_provider", "model", "model_catalog_json", "openai_base_url", "service_tier")

    foreach ($rawLine in $lines) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith("#")) { continue }

        # 解析 TOML 表头
        if ($line -match '^\[([^\]]+)\]\s*$') {
            $currentSection = $Matches[1].Trim()
            continue
        }

        # 顶层安全标量提取
        if ($currentSection -eq "") {
            if ($line -match '^([A-Za-z0-9_-]+)\s*=\s*(.+)$') {
                $k = $Matches[1].Trim()
                $v = $Matches[2].Trim()
                if ($topScalarAllowed -contains $k) {
                    # 将相对路径的 model_catalog_json 转为绝对路径并转义反斜杠
                    if ($k -eq "model_catalog_json" -and $v -match '^"([^"]+)"$') {
                        $catVal = $Matches[1]
                        if (-not [System.IO.Path]::IsPathRooted($catVal)) {
                            $catVal = Join-Path $codexHome $catVal
                        }
                        $escapedCat = $catVal.Replace('\', '\\')
                        $v = "`"$escapedCat`""
                    }
                    $resArgs.Add("-c")
                    $resArgs.Add("$k=$v")
                }
            }
            continue
        }

        # 提取 [model_providers.<name>] 网关配置（支持内联 http_headers 表拆解为 dotted key）
        if ($currentSection -match '^model_providers\.([A-Za-z0-9_-]+)$') {
            if ($line -match '^([A-Za-z0-9_-]+)\s*=\s*(.+)$') {
                $k = $Matches[1].Trim()
                $v = $Matches[2].Trim()
                if ($k -eq "http_headers" -and $v -match '^\{(.+)\}$') {
                    $inner = $Matches[1]
                    $pairs = $inner -split ','
                    foreach ($pair in $pairs) {
                        if ($pair -match '^\s*"?([A-Za-z0-9_-]+)"?\s*=\s*(.+?)\s*$') {
                            $hk = $Matches[1].Trim()
                            $hv = $Matches[2].Trim()
                            $resArgs.Add("-c")
                            $resArgs.Add("$currentSection.http_headers.$hk=$hv")
                        }
                    }
                } else {
                    $resArgs.Add("-c")
                    $resArgs.Add("$currentSection.$k=$v")
                }
            }
        }
    }

    $resArgs.Add("-c"); $resArgs.Add("model_reasoning_effort=`"$Effort`"")
    $resArgs.Add("-c"); $resArgs.Add("approval_policy=`"never`"")
    return $resArgs.ToArray()
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()

# 标准 Win32 CommandLineToArgvW 参数转义（防止 Start-Process 拼接含空格或引号的参数时丢失边界）
function Format-Win32Arg {
    param([AllowEmptyString()][string]$Arg)
    if ($Arg.Length -eq 0) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    $escaped = [regex]::Replace($Arg, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return "`"$escaped`""
}

function Join-Win32Args {
    param([string[]]$ArgArray)
    return (($ArgArray | ForEach-Object { Format-Win32Arg $_ }) -join " ")
}

if ($Engine -eq "claude") {
    $claudeExe = Resolve-ClaudeExe
    $rawJsonOut = Join-Path $runtimeDir "claude_${Role}_${stamp}_out.json"
    $rawErrOut = Join-Path $runtimeDir "claude_${Role}_${stamp}_err.log"

    # 构建只读且免审批参数；通过短 ASCII 引导词让 Claude 直接用 Read 工具加载完整 UTF-8 指令文件
    $cliArgs = [System.Collections.Generic.List[string]]::new()
    $cliArgs.Add("-p")
    if (-not [string]::IsNullOrWhiteSpace($activeSessionId)) {
        $cliArgs.Add("--resume")
        $cliArgs.Add($activeSessionId)
    }
    $cliArgs.Add("--tools"); $cliArgs.Add("Read,Glob,Grep")
    $cliArgs.Add("--allowedTools"); $cliArgs.Add("Read,Glob,Grep")
    $cliArgs.Add("--add-dir"); $cliArgs.Add($FlowDir)
    $cliArgs.Add("--add-dir"); $cliArgs.Add($runtimeDir)
    $cliArgs.Add("--strict-mcp-config")
    $cliArgs.Add("--output-format"); $cliArgs.Add("json")

    if (-not [string]::IsNullOrWhiteSpace($SchemaFile)) {
        if (-not (Test-Path -LiteralPath $SchemaFile)) {
            throw "未找到 SchemaFile: $SchemaFile"
        }
        $schemaCompact = (Get-Content -LiteralPath $SchemaFile -Raw -Encoding UTF8 | ConvertFrom-Json | ConvertTo-Json -Depth 20 -Compress)
        $cliArgs.Add("--json-schema"); $cliArgs.Add($schemaCompact)
    }

    $promptPosix = $assembledPromptFile -replace '\\', '/'
    $bootstrapInstruction = "Use the Read tool to read the full task specification at $promptPosix and execute every instruction inside it thoroughly. Respond in Simplified Chinese unless specified otherwise."
    $cliArgs.Add($bootstrapInstruction)

    # 在目标工作区启动进程，仅重定向 stdout 与 stderr（不挂载文件到 stdin，规避 Windows 下 claude.exe stdin 阻塞）
    $claudeArgLine = Join-Win32Args -ArgArray $cliArgs.ToArray()
    $proc = Start-Process -FilePath $claudeExe -ArgumentList $claudeArgLine -WorkingDirectory $WorkDir -NoNewWindow -PassThru -RedirectStandardOutput $rawJsonOut -RedirectStandardError $rawErrOut

    $finished = $proc.WaitForExit($TimeoutSec * 1000)
    $sw.Stop()
    if (-not $finished) {
        taskkill /PID $proc.Id /T /F 2>&1 | Out-Null
        throw "Claude CLI 执行超时（超过 ${TimeoutSec}s）。错误日志: $rawErrOut"
    }

    if ($proc.ExitCode -ne 0) {
        $errText = if (Test-Path -LiteralPath $rawErrOut) { Get-Content -LiteralPath $rawErrOut -Raw -Encoding UTF8 } else { "" }
        throw "Claude CLI 非零退出 (ExitCode=$($proc.ExitCode))。错误信息: $errText"
    }

    $rawContent = [System.IO.File]::ReadAllText($rawJsonOut, [System.Text.Encoding]::UTF8)
    $events = $rawContent | ConvertFrom-Json
    $resultEvent = $events | Where-Object { $_.type -eq "result" } | Select-Object -Last 1
    if (-not $resultEvent) {
        throw "无法从 Claude JSON 输出中解析 result 事件。原始输出文件: $rawJsonOut"
    }
    if ($resultEvent.is_error) {
        throw "Claude 返回错误状态: $($resultEvent.result)"
    }

    $finalText = if ($null -ne $resultEvent.structured_output) {
        $resultEvent.structured_output | ConvertTo-Json -Depth 20
    } else {
        [string]$resultEvent.result
    }

    if ([string]::IsNullOrWhiteSpace($finalText)) { throw 'Claude 返回了空回复。' }
    $returnedSession = if ($resultEvent.session_id) { [string]$resultEvent.session_id } else { $activeSessionId }
    Save-Result -Text $finalText -Id $returnedSession

    [PSCustomObject]@{
        status       = "OK"
        engine       = "claude"
        role         = $Role
        resumed      = [bool](-not [string]::IsNullOrWhiteSpace($activeSessionId))
        session_id   = $returnedSession
        duration_ms  = $sw.ElapsedMilliseconds
        denials      = @($resultEvent.permission_denials).Count
        output_file  = $OutputFile
    } | ConvertTo-Json -Compress
    exit 0
}

if ($Engine -eq "codex") {
    $codexExe = Resolve-CodexExe
    $rawJsonlOut = Join-Path $runtimeDir "codex_${Role}_${stamp}_events.jsonl"
    $rawErrOut = Join-Path $runtimeDir "codex_${Role}_${stamp}_err.log"
    $lastMsgTmp = Join-Path $runtimeDir "codex_${Role}_${stamp}_last.txt"

    $cleanCfgArgs = Get-CleanCodexConfigArgs -Effort $ReasoningEffort
    $cliArgs = [System.Collections.Generic.List[string]]::new()

    # -s 和 -C 属于 exec，必须放在 resume 子命令之前。
    $cliArgs.AddRange([string[]]@('exec', '-s', 'read-only', '-C', $WorkDir))
    if ($activeSessionId) { $cliArgs.Add('resume') }
    $cliArgs.AddRange([string[]]$cleanCfgArgs)
    $cliArgs.Add('--skip-git-repo-check')
    if ($SchemaFile) {
        $cliArgs.Add('--output-schema')
        $cliArgs.Add((Resolve-Path -LiteralPath $SchemaFile).Path)
    }
    $cliArgs.AddRange([string[]]@('--json', '-o', $lastMsgTmp))
    if ($activeSessionId) { $cliArgs.Add($activeSessionId) }
    $cliArgs.Add('-')

    $codexArgLine = Join-Win32Args -ArgArray $cliArgs.ToArray()
    $proc = Start-Process -FilePath $codexExe -ArgumentList $codexArgLine -WorkingDirectory $WorkDir -NoNewWindow -PassThru -RedirectStandardInput $assembledPromptFile -RedirectStandardOutput $rawJsonlOut -RedirectStandardError $rawErrOut

    $finished = $proc.WaitForExit($TimeoutSec * 1000)
    $sw.Stop()
    if (-not $finished) {
        taskkill /PID $proc.Id /T /F 2>&1 | Out-Null
        throw "Codex CLI 执行超时（超过 ${TimeoutSec}s）。事件日志: $rawJsonlOut | 错误日志: $rawErrOut"
    }

    if ($proc.ExitCode -ne 0) {
        $errText = if (Test-Path -LiteralPath $rawErrOut) { Get-Content -LiteralPath $rawErrOut -Raw -Encoding UTF8 } else { "" }
        throw "Codex CLI 非零退出 (ExitCode=$($proc.ExitCode))。错误信息: $errText"
    }

    # 提取 thread_id 与兜底 agent_message
    $returnedThreadId = $activeSessionId
    $fallbackText = ""
    if (Test-Path -LiteralPath $rawJsonlOut) {
        foreach ($line in [System.IO.File]::ReadAllLines($rawJsonlOut, [System.Text.Encoding]::UTF8)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try {
                $evt = $line | ConvertFrom-Json
                if ($evt.type -eq "thread.started" -and $evt.thread_id) {
                    $returnedThreadId = [string]$evt.thread_id
                }
                if ($evt.type -eq "item.completed" -and $evt.item -and $evt.item.type -eq "agent_message" -and $evt.item.text) {
                    $fallbackText = [string]$evt.item.text
                }
            } catch {
                continue
            }
        }
    }

    $finalText = if ((Test-Path -LiteralPath $lastMsgTmp) -and ((Get-Item -LiteralPath $lastMsgTmp).Length -gt 0)) {
        [System.IO.File]::ReadAllText($lastMsgTmp, [System.Text.Encoding]::UTF8)
    } elseif (-not $SchemaFile) {
        $fallbackText
    }

    if ([string]::IsNullOrWhiteSpace($finalText)) {
        throw "Codex CLI 未产出有效回复内容。请检查事件日志: $rawJsonlOut"
    }

    Save-Result -Text $finalText -Id $returnedThreadId

    [PSCustomObject]@{
        status       = "OK"
        engine       = "codex"
        role         = $Role
        resumed      = [bool](-not [string]::IsNullOrWhiteSpace($activeSessionId))
        session_id   = $returnedThreadId
        duration_ms  = $sw.ElapsedMilliseconds
        output_file  = $OutputFile
    } | ConvertTo-Json -Compress
    exit 0
}
