# tri-model-flow

**简体中文** · [English](README.en.md) · [日本語](README.ja.md) · [Español](README.es.md)

在一个 Agent 会话中协同 Claude Code、Antigravity 和 Codex。Claude Code 与 Antigravity 分别调研，Antigravity 实现和测试，Codex 审查方案和代码。协调者负责汇总、判断验收结果和发起返工。本项目是一个 Agent Skill，工作流定义见 [SKILL.md](SKILL.md)。

## 环境要求

- Windows 和 PowerShell 7（`pwsh.exe`）。从 GitHub 克隆还需要 Git 和此仓库的读取权限。
- 按所用模式安装并登录 Claude Code（`claude`）、Antigravity（`agy`）和 Codex（`codex`）。默认与独立模式中的 Claude、Codex 桥接使用 Windows 原生 CLI，支持脚本中探测的 npm 安装布局。包管理器或安装路径不同时，检查 [桥接脚本](scripts/cli_bridge.ps1) 的可执行文件定位。
- 使用 Orca 调度时，在本机 Orca 中打开目标项目，确保所需 Worker 能在该工作区启动。运行 `orca agent installed --environment local --json` 检查 Orca 识别出的 Agent。Orca 会话设置了 `ORCA_CLI_COMMAND` 时优先使用该路径。

## 安装

打开 PowerShell 7，把仓库克隆到共享 Skill 目录。已有安装时，先检查现有目录的来源，使用下方的更新方法。

```powershell
$skillDir = Join-Path $env:USERPROFILE '.agents/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $skillDir) | Out-Null
git clone https://github.com/qingliwei/tri-model-flow.git $skillDir
```

Codex 和当前版本的 Antigravity 可以从共享目录发现此 Skill。Claude Code 使用 `~/.claude/skills`，可以创建一个 Windows 目录链接，让它读取同一份文件。若 Antigravity 已经有一份 `~/.gemini/config/skills/tri-model-flow`，优先检查这份安装，避免加载旧版本。

```powershell
$claudeSkillDir = Join-Path $env:USERPROFILE '.claude/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $claudeSkillDir) | Out-Null
if (-not (Test-Path -LiteralPath $claudeSkillDir)) {
    New-Item -ItemType Junction -Path $claudeSkillDir -Target $skillDir | Out-Null
}
```

安装后打开新的 Agent 会话。若宿主的 Skill 发现目录有自定义设置，请确保它包含上述路径，或将整个仓库放到宿主实际使用的 Skill 目录。

## 使用

在 Orca 中打开目标项目，用 Claude Code 或 Antigravity 输入 `/tri-model-flow`，随后描述任务。在 Codex 中用 `$tri-model-flow`，或直接说“使用 tri-model-flow”。

```text
使用 tri-model-flow 轻量模式，修复搜索框清空后列表没有恢复的问题。
验收标准是清空后恢复完整列表，并通过项目相关测试。
我授权你按满足这些要求的简案实施。
```

| 模式 | 调度方式 | 适用场景 |
| --- | --- | --- |
| `Orca`（默认） | Orca 启动 Antigravity Worker。Claude 和 Codex 通过只读 CLI 工作 | 在 Orca 中保留只读规划和审查 |
| `Native` | 所有外派阶段都使用 Orca Worker。权限沿用 Orca 设置 | 在 Orca 中查看全部 Worker |
| `Standalone` | Antigravity 宿主调研和实现。Claude 和 Codex 通过只读 CLI 工作 | 独立 Antigravity 窗口 |

在任务里说“使用 Native 全原生模式”或“使用 Standalone 独立模式”即可选择。完整流程先确认融合方案，再做方案审查和实现。若用户已授权按方案直接实施，协调者可以继续推进。轻量模式跳过并行规划和方案审查，保留实现、测试、自审和代码终审。

[阶段脚本](scripts/run_stage.ps1) 负责派工，[验收脚本](scripts/review_gate.ps1) 检查 [审查报告](references/codex-review-schema.json)。测试失败、证据缺失、审查轮次耗尽仍有阻断问题时，协调者按 [工作流](SKILL.md) 处理。流程简报、运行日志和会话记录放在项目外的暂存目录。

## 更新与排错

- 已用 Git 安装时，在实际克隆目录运行 `git pull --ff-only`，再打开新的 Agent 会话。使用目录链接的入口会读取更新后的同一份文件。
- 找不到 Skill 时，检查安装目录的顶层是否含有 `SKILL.md`、`scripts/` 和 `references/`。检查宿主是否加载了其他位置的同名 Skill。
- 桥接启动失败时，先用 `pwsh -NoProfile -Command '$PSVersionTable.PSVersion'` 检查是否为 PowerShell 7，再检查 Claude 和 Codex CLI 的安装及登录状态。
- Orca 派工失败时，先根据阶段生成的 `*.receipt.json` 和 Orca 错误检查任务是否已经启动。独立 Antigravity 窗口应明确使用 `Standalone`。
- 审查报告校验失败时，根据报错查看 `*.invalid.json`。若已保存会话 ID，协调者可加 `-Resume` 续接同一轮修正报告。

Orca 的 Worker、回执和消息行为详见 [Orca 编排文档](https://orca.dev/docs/cli/orchestration)。
