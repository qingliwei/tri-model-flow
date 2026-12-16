# tri-model-flow

[简体中文](README.md) · **English** · [日本語](README.ja.md) · [Español](README.es.md)

Coordinate Claude Code, Antigravity, and Codex from one agent session. Claude Code and Antigravity research independently, Antigravity implements and tests, and Codex reviews the plan and code. The coordinator combines the results, evaluates acceptance, and sends issues back for fixes. See [SKILL.md](SKILL.md) for the workflow definition.

## Requirements

- Windows and PowerShell 7 (`pwsh.exe`). Cloning from GitHub also requires Git and read access to this repository.
- Install and sign in to the tools required by your mode: Claude Code (`claude`), Antigravity (`agy`), and Codex (`codex`). In the default and standalone modes, the bridge uses native Windows executables for Claude and Codex. If your installation layout differs from the npm layout the script detects, check how the [CLI bridge](scripts/cli_bridge.ps1) locates the executables.
- For Orca modes, open the project in your local Orca instance and make sure the required workers can launch in that workspace. Run `orca agent installed --environment local --json` to see which agents Orca recognizes. When `ORCA_CLI_COMMAND` is set, the script uses that executable first.

## Installation

In PowerShell 7, clone the repository to the shared skill directory. For an existing installation, identify which copy your agent loads and follow the update instructions below.

```powershell
$skillDir = Join-Path $env:USERPROFILE '.agents/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $skillDir) | Out-Null
git clone https://github.com/qingliwei/tri-model-flow.git $skillDir
```

Codex and current Antigravity versions can discover the skill in this shared directory. Claude Code uses `~/.claude/skills`. On Windows, create a directory junction so it loads the same copy. If you already have a copy under `~/.gemini/config/skills/tri-model-flow`, check whether Antigravity is loading that installation first.

```powershell
$claudeSkillDir = Join-Path $env:USERPROFILE '.claude/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $claudeSkillDir) | Out-Null
if (-not (Test-Path -LiteralPath $claudeSkillDir)) {
    New-Item -ItemType Junction -Path $claudeSkillDir -Target $skillDir | Out-Null
}
```

Start a new agent session after installation. If your agent uses a custom skill directory, add the shared path to its discovery settings or place the whole repository in the directory it scans.

## Usage

Open the project in Orca. In Claude Code or Antigravity, invoke `/tri-model-flow` and describe the task. In Codex, use `$tri-model-flow` or ask it to use the skill by name.

```text
Use tri-model-flow in lightweight mode to fix the search box.
Clearing the search should restore the full list, and the relevant tests must pass.
You can proceed with a short plan that meets these criteria.
```

| Mode | How agents run | Use when |
| --- | --- | --- |
| `Orca` (default) | Orca launches Antigravity workers. Claude and Codex use the read-only CLI bridge. | You want read-only planning and review in Orca. |
| `Native` | All delegated stages run as Orca workers under Orca's permission settings. | You want to see every worker in Orca. |
| `Standalone` | The Antigravity session handles research and implementation. Claude and Codex use the read-only CLI bridge. | You are working in a standalone Antigravity window. |

Name the mode in your request. The full workflow combines the research into a plan, confirms it with you, then reviews and implements it. You can authorize the coordinator to proceed once it has a plan. Lightweight mode skips parallel planning and plan review, then runs implementation, tests, self-review, and final code review.

The [stage runner](scripts/run_stage.ps1) dispatches tasks, and the [review gate](scripts/review_gate.ps1) checks reports against the [review schema](references/codex-review-schema.json). The coordinator follows the [workflow](SKILL.md) if required tests fail, evidence is missing, or blockers remain when the review limit is reached. Task notes, logs, and session records are stored in a scratch directory outside the project.

## Updates and troubleshooting

- To update a Git installation, run `git pull --ff-only` in the actual clone and open a new agent session. Directory junctions point to that same copy.
- If the skill is missing, check for `SKILL.md`, `scripts/`, and `references/` at the top of the installation directory. Check whether the agent has loaded another copy with the same name.
- If the CLI bridge fails to start, verify that `pwsh -NoProfile -Command '$PSVersionTable.PSVersion'` reports PowerShell 7. Check that Claude and Codex are installed and signed in.
- If an Orca dispatch fails, use the stage's `*.receipt.json` and the error message to check whether the task already started. Explicitly select `Standalone` in a standalone Antigravity window.
- If report validation fails, open the `*.invalid.json` file named in the error. If the session ID was saved, the coordinator can add `-Resume` to correct the report in the same round.

See the [Orca orchestration documentation](https://orca.dev/docs/cli/orchestration) for worker, receipt, and messaging behavior.
