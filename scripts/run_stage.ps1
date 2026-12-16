#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Plan', 'Research', 'PlanReview', 'Develop', 'CodeReview')]
    [string]$Stage,
    [Parameter(Mandatory)][string]$FlowDir,
    [Parameter(Mandatory)][string]$WorkDir,
    [ValidateSet('Orca', 'Native', 'Standalone')]
    [string]$Mode = 'Orca',
    [ValidateRange('Positive')][int]$Round = 1,
    [switch]$Lite,
    [switch]$Resume,
    [string]$RunId,
    [string]$DispatchId,
    [string]$Agent
)

$ErrorActionPreference = 'Stop'
$FlowDir = (Resolve-Path -LiteralPath $FlowDir).Path
$WorkDir = (Resolve-Path -LiteralPath $WorkDir).Path
Set-Location -LiteralPath $WorkDir
$references = Join-Path $PSScriptRoot '../references'
$schema = Join-Path $references 'codex-review-schema.json'
$brief = Join-Path $FlowDir '01-brief.md'
$plan = Join-Path $FlowDir '02-plan.md'
$log = Join-Path $FlowDir '03-review-log.md'
$checks = Join-Path $FlowDir '04-checks.md'
$review = $Stage -in 'PlanReview', 'CodeReview'
$native = $Mode -eq 'Native' -or ($Mode -eq 'Orca' -and $Stage -in 'Research', 'Develop')
if ($Mode -eq 'Standalone' -and $Stage -in 'Research', 'Develop') {
    throw '独立模式下调研和实现由 Antigravity 宿主执行。'
}
if (-not $native -and ($DispatchId -or $Agent)) { throw '仅 Orca Worker 接受派工参数。' }
if ($Resume -and ($native -or -not $review)) { throw '-Resume 用于续接修正本轮 CLI 审查报告。' }
if ($DispatchId -and $Round -eq 1) { throw '首轮请启动独立的 Worker。' }
if ($DispatchId -and $Agent) { throw '续派沿用原 Worker。' }
if ($Lite -and $Stage -notin 'Develop', 'CodeReview') { throw '轻量模式只调用实现和代码终审。' }
if (($Stage -eq 'PlanReview' -and $Round -gt 2) -or ($Stage -eq 'CodeReview' -and $Round -gt 3)) {
    throw '审查轮次已达上限，处理上一轮的验收结果。'
}

$role = switch ($Stage) {
    Plan       { 'claude_thinker' }
    Research   { 'antigravity_research' }
    PlanReview { 'codex_plan_reviewer' }
    Develop    { 'antigravity_developer' }
    CodeReview { 'codex_code_reviewer' }
}
if (-not $Agent) { $Agent = $role.Split('_')[0] }
$template = switch ($Stage) {
    PlanReview { if ($Round -eq 1) { '2A' } else { '2B' } }
    CodeReview { if ($Round -eq 1) { '3A' } else { '3B' } }
    Develop    { 'DEV' }
    default    { if ($Round -eq 1) { '1A' } else { '1B' } }
}
$templates = Get-Content -LiteralPath (Join-Path $references 'prompt-templates.md') -Raw -Encoding UTF8
$pattern = '(?ms)^### 模板 ' + $template + '.*?^```markdown(.+?)^```'
if ($templates -notmatch $pattern) { throw "找不到模板 $template。" }
$prompt = $Matches[1].Trim()
$documents = @($brief)
if ($Stage -notin 'Plan', 'Research') {
    if ($Lite -and $Round -eq 1 -and -not (Test-Path -LiteralPath $plan)) {
        # 兼容只在简报中记录已确认简案的旧轻量流程。
        Copy-Item -LiteralPath $brief -Destination $plan
    }
    $documents += $plan
    if ($Round -gt 1) { $documents += $log }
    if ($Stage -eq 'CodeReview') { $documents += $checks }
}
$stem = Join-Path $FlowDir ("{0}-r{1}" -f $Stage, $Round)
$outputFile = "$stem.$(if ($review) { 'json' } else { 'md' })"
foreach ($file in $documents) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or [string]::IsNullOrWhiteSpace([IO.File]::ReadAllText($file))) {
        throw "缺少本轮必要的任务记录或内容为空 $file"
    }
}
if ($review -and $native) {
    $prompt += "`n提供一个符合下列 Schema 的完整 JSON 对象。只将真实 P0/P1 记为阻断项，有阻断项必须返回 NEEDS_REVISION。`n"
    $prompt += Get-Content -LiteralPath $schema -Raw -Encoding UTF8
}
if (-not $native) {
    if ($Resume) {
        if (-not (Test-Path -LiteralPath "$outputFile.invalid.json" -PathType Leaf)) {
            throw "本轮没有待修正的审查报告 $outputFile.invalid.json"
        }
        $prompt += "`n`n上一条报告未通过校验。请修正 JSON 结构、问题编号或 verdict，并重新输出完整报告，保留已核实的发现。只要列出任何 P0 或 P1，verdict 必须为 NEEDS_REVISION。"
    }
    $params = @{
        Engine = $Agent
        Role = $role
        WorkDir = $WorkDir
        FlowDir = $FlowDir
        PromptFile = "$stem.prompt.md"
        EmbedFiles = $documents
        OutputFile = $outputFile
        Resume = $Resume -or $Round -gt 1
    }
    if ($review) { $params.SchemaFile = $schema }
    Set-Content -LiteralPath $params.PromptFile -Value $prompt -Encoding utf8NoBOM
    & "$PSScriptRoot/cli_bridge.ps1" @params
    return
}

# 沿用当前 Orca 会话的可执行文件。只在本机的受管工作区内派工。
$orca = if ($env:ORCA_CLI_COMMAND) { $env:ORCA_CLI_COMMAND } elseif ($env:ORCA_DEV_REPO_ROOT) { 'orca-dev' } else { 'orca' }
if (-not (Get-Command $orca -CommandType Application -ErrorAction SilentlyContinue)) {
    throw "找不到 Orca CLI $orca。请从 Orca 受管项目会话派工。若在独立 Antigravity 窗口，请选择 Standalone，由宿主完成调研和实现。"
}
$context = foreach ($file in $documents) {
    $body = Get-Content -LiteralPath $file -Raw -Encoding UTF8
    "## $([IO.Path]::GetFileName($file))`n$body"
}
$spec = @(
    "本轮角色 $Stage，第 $Round 轮。目标目录 $WorkDir。只处理此分配，遵守 Orca 下发的任务协议，禁止递归启动 tri-model-flow。"
    $context
    $prompt
    '通过本轮 worker_done 的正文提交完整结果。无法完成时报告 failed 和原因。'
) -join "`n`n"
$specFile = "$stem.spec.md"
$arguments = @('--environment', 'local', '--json')
if ($RunId) { $arguments += @('--run', $RunId) }
if ($DispatchId) {
    $arguments += @('--to', "dispatch:$DispatchId", '--subject', "$Stage r$Round", '--body-file', $specFile)
    $verb = 'send'
} else {
    $arguments += @('--worktree', 'current', '--agent', $Agent, '--task-title', "$Stage r$Round", '--spec-file', $specFile)
    $verb = 'worker-start'
}
# 原子占用本轮文件，阻止两个并发重试重复派工。失败后保留原始请求供 Orca 恢复。
$stream = [IO.File]::Open($specFile, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
try {
    $bytes = [Text.Encoding]::UTF8.GetBytes($spec)
    $stream.Write($bytes, 0, $bytes.Length)
} finally {
    $stream.Dispose()
}
& $orca orchestration $verb @arguments | Tee-Object -LiteralPath "$stem.receipt.json"
$status = $LASTEXITCODE
if ($status -ne 0 -and -not ($env:ORCA_AGENT_SESSION_ID -or $env:ORCA_TERMINAL_HANDLE)) {
    [Console]::Error.WriteLine('当前进程缺少 Orca 会话标识。请核对派工回执和恢复步骤。独立 Antigravity 会话使用 Standalone。')
}
exit $status
