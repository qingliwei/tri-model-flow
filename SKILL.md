---
name: tri-model-flow
description: >-
  在用户要求 tri-model-flow、三模型协同、多模型编排或双线思考加 Codex 审查时使用。
  从 Claude Code、Antigravity 或 Codex 发起，协调 Claude 规划、Antigravity 实现与验证、Codex 独立审查和有限轮返工。支持 Orca 和 Antigravity 独立模式。
---

# 三模型协同开发

当前会话是协调者，负责派工、汇总、验证证据和裁决。若收到带 Task 和 Dispatch ID 的 Orca 任务，按派工前文只做本轮工作并回报，避免递归编排。确认角色和工作目录后，自动推进到下一个需要用户决策的节点。

## 选择执行方式

在 Windows 使用 PowerShell 7（`pwsh.exe`）。`$skill` 是本文件所在目录，`$work` 是项目绝对路径。模板与 Schema 由 [run_stage.ps1](scripts/run_stage.ps1) 加载。所有入口共用下列分工，用户明确指定的分工优先。

| 模式 | Plan | Research | Develop | PlanReview / CodeReview |
| --- | --- | --- | --- | --- |
| `Orca` 默认 | Claude 只读 CLI | Antigravity Worker | Antigravity Worker | 独立 Codex 只读 CLI 会话 |
| `Native` 全原生 | Claude Worker | Antigravity Worker | Antigravity Worker | 两个 Codex Worker |
| `Standalone` 独立 | Claude 只读 CLI | Antigravity 的 research 子代理 | Antigravity 主代理与按需 self 子代理 | 独立 Codex 只读 CLI 会话 |

- 在本机 Orca 受管会话内默认用 `Orca`。需要全部 Worker 可见时使用 `Native`。原生审查依赖任务指令限制改动，Worker 权限沿用 Orca 设置。要求强制只读时使用默认模式下的 [CLI 桥接](scripts/cli_bridge.ps1)。
- 使用 Orca 时先按官方 `orchestration` 技能解析 Orca 可执行文件，加载 `skills get orchestration`。切到目标目录，使用 `worktree current`、`agent installed`、`orchestration run-current`（均加 `--environment local --json`）核对工作区、角色与 Run。Worker 的 `--worktree current` 要能访问此目录，后续使用同一份代码。若用户指定其他已安装 Agent，可为对应原生阶段传 `-Mode Native -Agent <id>`。记录本次映射，保持审查独立。
- 在独立 Antigravity 窗口使用 `-Mode Standalone`，由宿主完成调研与实现。原有 `invoke_subagent`、`send_message`、`update_steps`、`update_focus` 仅在宿主提供时使用。Orca 派工失败时先查回执与恢复步骤，确认未发出任务后再考虑切换执行方式。

## 准备任务

在项目外的会话暂存区或系统临时目录新建唯一的 `$flow`，恢复任务时复用原目录。用 UTF-8 维护下列文件。除业务代码和项目测试外，流程文件均放在此处。

- `01-brief.md` 记录原始需求、限制、用户历次反馈和决定。
- `02-plan.md` 记录确认后的方案、文件范围、验收标准和需要运行的检查。
- `03-review-log.md` 按阶段、轮次和问题编号记录审查、证据、采纳、驳回及修复结果。
- `04-checks.md` 每次自审后更新本轮代码对应的实际验证命令、退出码、结果及未执行项。

派工前确认所需文件存在。脚本每次处理一个阶段。命令示例中变量在各次工具调用中都要绑定实际值。每个脚本单独用 `pwsh.exe -NoProfile -NonInteractive -File` 执行，并检查退出状态、回执和报告内容。

```powershell
pwsh.exe -NoProfile -NonInteractive -File "$skill/scripts/run_stage.ps1" -Mode Orca -WorkDir $work -FlowDir $flow -Stage Plan -Round 1
```

### Orca 回执与恢复

- 同一目标共用一个 Run。没有绑定时首次 `worker-start` 自动创建。已有其他目标时先按官方指南 `run-create`，显式传 `-RunId`。并行首次启动多个原生 Worker 前先创建同一个 Run，再按官方 `skills get orchestration --reference references/parallel-start.md` 同时派工。
- 首次派工使用 `-Stage` 指定表中的阶段。脚本保存 `<Stage>-r<N>.spec.md` 和 `.receipt.json`。将 Run、Task、Dispatch、当前阶段和下一步记录到 `$flow` 中的工作笔记。收到回执先处理 `next`，本轮所有独立任务都已发出并收妥同步 CLI 的结果后结束当前回合，等待 Orca 自动唤醒。仅在唤醒要求时执行指定的 `check`。按官方指南处理 `ask`、`reply` 和异常回执。
- 匹配当前 Task 和 Dispatch 的 `worker_done`。`succeeded` 只代表结束，必须检查实际结果。对同一原生角色追加任务，用 `-DispatchId` 传上一次已结束的派工 ID（去掉 `dispatch:` 前缀），以新回执更新记录。不同角色、不同审查阶段各自首次派工。桥接模式用角色独立会话，`-Round` 大于 1 时自动续接。
- 启动失败或结果未知时保留原文件，按官方回执检查 `worker-list`、`worker-show` 和恢复命令。禁止盲目重派、轮询收件箱或用其他引擎重复施工。CLI 非零退出、报告无效、权限阻塞或证据不全时暂停对应阶段，排除原因后继续。旧结果不能充当本轮成功证据。

## 五阶段流程

### 1. 双线独立规划

并行发起 `Plan` 和 `Research`，只共享需求与项目背景。独立模式下由 Antigravity 用 [提示词模板](references/prompt-templates.md) 的 1A/1B 派发 `research`，开发用 DEV 模板，均由宿主直接执行对应步骤。取 Claude 的 `Plan-r1.md` 或原生回报及独立调研结果，列出共识、分歧、推荐方案和需拍板事项。先更新简报，再按需向两条线增量追问。获得用户确认后生成 `02-plan.md`。用户已明确授权按方案直接实施时，记录该授权并继续。

轻量模式适用于用户指定或范围明确的小改动。将已确认或已授权的简案与验收标准写入简报和方案，跳到第 3 阶段。仅给 `run_stage.ps1` 传 `-Lite`。兼容旧版仅在简报中记录简案的任务，脚本会在首轮补齐方案。

### 2. 方案审查，最多两轮

启动 `PlanReview`，对照源码、调用方和用户需求仲裁。修订写回方案，需要改变产品行为的决策交用户。`REVISE` 时更新台账，第二轮用模板 2B 续接原角色，核实修订和驳回依据。只有通过后才允许施工。

### 3. 实现与验证

在原生或默认模式启动 `Develop`，独立模式由宿主执行 DEV 模板。每个角色首轮从 1 开始计数。检查真实构建、测试和验收结果。每次开发返工前，先创建或追加 `03-review-log.md`，记录失败命令、退出码、错误摘要和具体待修项，再用原开发者的最新 Dispatch ID 续派。`Develop` 轮次独立递增，连续两次未解决同一失败或缺少必要条件时标明阻塞。

### 4. 自审

核对 `git status`、暂存与未暂存的差异、新文件和相关调用链，区分任务开始前的改动。检查需求遗漏、状态错误及用户操作路径。任何修复后重新验证，写入 `04-checks.md`。必要检查失败或缺失时回到第 3 阶段，无法补齐时报告 `BLOCKED`。

### 5. 独立终审，最多三轮

以全新 `CodeReview` 审查实现。按下方裁决，`REVISE` 时将采纳意见派回原开发者，重复第 3、4 阶段，再续接原终审角色。

## 验收与汇报

桥接脚本将报告存为 `PlanReview-r<N>.json` 或 `CodeReview-r<N>.json`。原生模式把当前回报的完整 JSON 原样保存到同名文件。审核每条发现的触发路径和影响，采纳真实缺陷，驳回超出需求的抽象或缺少实际依据的建议。驳回 P0/P1 必须记录具体源码或可复现证据，并单独提供本轮 JSON 对象，例如 `{"F-01":"src/view.ts 第 21 行已提前返回，空输入用例通过"}`。逐轮处理，前轮已采纳但仍未解决的阻断项必须继续跟进。

CLI 返回的报告未通过校验时，读取报错中的 `*.invalid.json`。会话 ID 已保存时，给原 `run_stage.ps1` 命令加 `-Resume`，在相同阶段和轮次续接一次以修正报告。仅当脚本成功返回本轮正式报告后才进行验收。仍失败时报告具体阻塞。

```powershell
pwsh.exe -NoProfile -NonInteractive -File "$skill/scripts/review_gate.ps1" -Stage Plan -Round 1 -ReportFile "$flow/PlanReview-r1.json"
pwsh.exe -NoProfile -NonInteractive -File "$skill/scripts/review_gate.ps1" -Stage Code -Round 1 -ReportFile "$flow/CodeReview-r1.json" -Checks Passed
```

有驳回时加 `-DismissalFile <本轮证据文件>`。仅在已核对当前版本全部必要验证通过时传 `-Checks Passed`，否则传 `Failed` 或 `Missing`。脚本校验 [报告结构](references/codex-review-schema.json) 和判定一致性。退出码为零后仍需读取 `status`。

- `REVISE` 按待修编号返工并复审。
- `BLOCKED` 停止自动循环并报告缺失验证或仍未解决的问题。达到上限时保持该结论。
- `PASS` 或 `PASS_WITH_DISPUTES` 才可推进。终审后汇报实际分工、变更、验证、各轮问题与裁决。任一阶段保留争议时最终标记 `PASS_WITH_DISPUTES`。
