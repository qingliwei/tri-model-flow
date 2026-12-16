# tri-model-flow

[简体中文](README.md) · [English](README.en.md) · **日本語** · [Español](README.es.md)

1 つのエージェントセッションから Claude Code、Antigravity、Codex を連携させます。Claude Code と Antigravity が別々に調査し、Antigravity が実装とテスト、Codex が計画とコードのレビューを担当します。進行役は結果を取りまとめ、受け入れ基準を確認し、必要な修正を依頼します。ワークフローの定義は [SKILL.md](SKILL.md) を参照してください。

## 動作環境

- Windows と PowerShell 7（`pwsh.exe`）。GitHub からクローンするには、Git とリポジトリの読み取り権限も必要です。
- 使用するモードに応じて Claude Code（`claude`）、Antigravity（`agy`）、Codex（`codex`）をインストールしてログインします。既定モードとスタンドアロンモードでは、Claude と Codex の Windows ネイティブ CLI をブリッジ経由で使用します。npm の標準的な配置と異なる場合は、[CLI ブリッジ](scripts/cli_bridge.ps1) の実行ファイル検出方法を確認してください。
- Orca を使う場合は、ローカルの Orca で対象プロジェクトを開き、そのワークスペースで必要なワーカーを起動できることを確認します。Orca が認識したエージェントは `orca agent installed --environment local --json` で確認できます。`ORCA_CLI_COMMAND` が設定されていれば、その実行ファイルが優先されます。

## インストール

PowerShell 7 でリポジトリを共有スキルディレクトリにクローンします。インストール済みの場合は、実際に読み込まれているコピーを確認してから、下記の更新手順に進んでください。

```powershell
$skillDir = Join-Path $env:USERPROFILE '.agents/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $skillDir) | Out-Null
git clone https://github.com/qingliwei/tri-model-flow.git $skillDir
```

Codex と現行バージョンの Antigravity は共有ディレクトリからスキルを検出できます。Claude Code は `~/.claude/skills` を使うため、Windows のディレクトリジャンクションを作成すると同じファイルを参照できます。`~/.gemini/config/skills/tri-model-flow` に既存のコピーがある場合は、Antigravity がそちらを優先していないか確認してください。

```powershell
$claudeSkillDir = Join-Path $env:USERPROFILE '.claude/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $claudeSkillDir) | Out-Null
if (-not (Test-Path -LiteralPath $claudeSkillDir)) {
    New-Item -ItemType Junction -Path $claudeSkillDir -Target $skillDir | Out-Null
}
```

インストール後に新しいエージェントセッションを開きます。スキルの検索先を変更している場合は、共有パスを検索先に追加するか、エージェントが検索するディレクトリにリポジトリ全体を配置してください。

## 使い方

Orca で対象プロジェクトを開きます。Claude Code または Antigravity では `/tri-model-flow` を実行し、作業内容を伝えます。Codex では `$tri-model-flow` を使うか、スキル名を指定してください。

```text
tri-model-flow の軽量モードで検索ボックスを修正してください。
検索語を消去したら一覧全体が復元され、関連テストがすべて通ることが受け入れ条件です。
この条件を満たす簡単な計画で実装に進んで構いません。
```

| モード | 実行方法 | 用途 |
| --- | --- | --- |
| `Orca`（既定） | Orca が Antigravity のワーカーを起動します。Claude と Codex は読み取り専用の CLI ブリッジを使います。 | Orca で計画とレビューを読み取り専用にしたい場合。 |
| `Native` | 委任する工程をすべて Orca のワーカーで実行します。権限は Orca の設定に従います。 | Orca ですべてのワーカーを確認したい場合。 |
| `Standalone` | Antigravity が調査と実装を担当します。Claude と Codex は読み取り専用の CLI ブリッジを使います。 | Antigravity を単独で使う場合。 |

依頼文でモードを指定できます。通常は、調査結果をまとめた計画についてユーザーの確認を受け、計画レビューと実装へ進みます。計画に沿ってそのまま実装するよう事前に許可することもできます。軽量モードでは並行調査と計画レビューを省き、実装、テスト、自己レビュー、最終コードレビューを行います。

[工程スクリプト](scripts/run_stage.ps1) がタスクを割り当て、[判定スクリプト](scripts/review_gate.ps1) が報告を[レビュースキーマ](references/codex-review-schema.json)に照らして検証します。必須テストの失敗、根拠の不足、レビュー回数の上限に達しても解決していない問題がある場合、進行役は [SKILL.md](SKILL.md) の手順に従います。タスクのメモ、ログ、セッション記録はプロジェクト外の作業用ディレクトリに保存します。

## 更新とトラブルシューティング

- Git でインストールした場合は、クローン先で `git pull --ff-only` を実行し、新しいセッションを開きます。ディレクトリジャンクションは同じコピーを参照します。
- スキルが見つからない場合は、インストール先の直下に `SKILL.md`、`scripts/`、`references/` があるか確認します。同名の別のコピーが読み込まれていないかも確認してください。
- CLI ブリッジが起動しない場合は、`pwsh -NoProfile -Command '$PSVersionTable.PSVersion'` で PowerShell 7 を使用していることを確認し、Claude と Codex のインストールとログイン状況を確認してください。
- Orca のタスク割り当てが失敗した場合は、`*.receipt.json` とエラーを確認し、タスクがすでに起動しているか調べてください。Antigravity を単独で使う場合は `Standalone` を明示します。
- レビュー報告の検証に失敗した場合は、エラーに示された `*.invalid.json` を開きます。セッション ID が保存されていれば、進行役は `-Resume` を追加して同じラウンドで報告を修正できます。

ワーカー、実行結果、メッセージの詳細は [Orca のオーケストレーションガイド](https://orca.dev/docs/cli/orchestration)を参照してください。
