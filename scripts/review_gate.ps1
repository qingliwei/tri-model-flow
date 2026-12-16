#Requires -Version 7.0
[CmdletBinding(DefaultParameterSetName = 'Gate')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Validate')]
    [string]$Json,
    [string]$SchemaFile = "$PSScriptRoot/../references/codex-review-schema.json",

    [Parameter(Mandatory, ParameterSetName = 'Gate')]
    [string]$ReportFile,
    [Parameter(Mandatory, ParameterSetName = 'Gate')]
    [ValidateSet('Plan', 'Code')]
    [string]$Stage,
    [Parameter(Mandatory, ParameterSetName = 'Gate')]
    [ValidateRange(1, 3)]
    [int]$Round,
    [Parameter(ParameterSetName = 'Gate')]
    [ValidateSet('Passed', 'Failed', 'Missing')]
    [string]$Checks = 'Missing',
    [Parameter(ParameterSetName = 'Gate')]
    [string]$DismissalFile
)

$ErrorActionPreference = 'Stop'
if ($ReportFile) {
    $Json = Get-Content -LiteralPath $ReportFile -Raw -Encoding UTF8
}
if (-not (Test-Json -Json $Json -SchemaFile $SchemaFile)) {
    throw '审查报告未通过 JSON Schema 校验。'
}
# 桥接脚本也允许调用者传入其他用途的 Schema。
if ((Resolve-Path -LiteralPath $SchemaFile).Path -ne (Resolve-Path -LiteralPath "$PSScriptRoot/../references/codex-review-schema.json").Path) {
    if ($ReportFile) { throw '验收须使用本技能的审查 Schema。' }
    return
}

$report = $Json | ConvertFrom-Json
$blockers = @($report.findings | Where-Object severity -in 'P0', 'P1')
if (($report.verdict -eq 'PASS') -ne ($blockers.Count -eq 0)) {
    throw 'verdict 与阻断问题列表不一致。'
}
if ($report.findings | Group-Object id | Where-Object Count -gt 1) {
    throw '报告中的问题编号重复。'
}
if (-not $ReportFile) { return }

$limit = if ($Stage -eq 'Plan') { 2 } else { 3 }
if ($Round -gt $limit) { throw '审查轮次超出上限。' }
$dismissed = @{}
if ($DismissalFile) {
    $dismissed = Get-Content -LiteralPath $DismissalFile -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable -NoEnumerate
    if ($dismissed -isnot [System.Collections.IDictionary]) { throw '驳回记录须为编号到证据的 JSON 对象。' }
    foreach ($id in $dismissed.Keys) {
        if ($id -cnotin $blockers.id -or $dismissed[$id] -isnot [string] -or [string]::IsNullOrWhiteSpace($dismissed[$id])) {
            throw "驳回记录缺少对应的阻断问题或证据，编号 $id。"
        }
    }
}
$open = @($blockers | Where-Object { -not $dismissed.Contains($_.id) } | ForEach-Object id)
$status = if ($Stage -eq 'Code' -and $Checks -ne 'Passed') {
    'BLOCKED'
} elseif ($open.Count -gt 0) {
    if ($Round -lt $limit) { 'REVISE' } else { 'BLOCKED' }
} elseif ($dismissed.Count -gt 0) {
    'PASS_WITH_DISPUTES'
} else {
    'PASS'
}
[pscustomobject]@{ status = $status; stage = $Stage; round = $Round; open = $open; checks = $Checks } | ConvertTo-Json -Compress
