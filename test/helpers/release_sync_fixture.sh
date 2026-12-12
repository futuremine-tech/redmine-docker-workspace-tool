# テスト用: make-copy-for-release.bash の同期元となる疑似リポジトリを構築する。
# 本番と同じネスト構成（<base>/Futuremine/redmine-docker-workspace-tool_private）で作るのは、
# TARGET算出ロジック（dirnameを2段遡る）を本番と同じ経路で検証するため。

build_fixture_repo() {
  local base="$1"
  local repo="$base/Futuremine/redmine-docker-workspace-tool_private"

  mkdir -p "$repo"

  # 開発専用ディレクトリ（丸ごと除外対象）
  mkdir -p "$repo/.git"
  echo "ref: refs/heads/main" > "$repo/.git/HEAD"
  mkdir -p "$repo/.claude/skills/release-sync"
  echo "skill" > "$repo/.claude/skills/release-sync/SKILL.md"
  mkdir -p "$repo/develop/scripts"
  echo "dummy" > "$repo/develop/scripts/make-copy-for-release.bash"
  mkdir -p "$repo/drafts"
  echo "draft" > "$repo/drafts/note.md"
  mkdir -p "$repo/.vscode"
  echo "{}" > "$repo/.vscode/settings.json"
  mkdir -p "$repo/.github/agents"
  echo "agent config" > "$repo/.github/agents/Architect.agent.md"

  # 除外しない通常ファイル
  echo "# redmine-docker-workspace-tool" > "$repo/README.md"
  echo "# redmine-docker-workspace-tool (ja)" > "$repo/README-ja.md"
  echo "MIT" > "$repo/LICENSE"
  echo "#!/bin/sh" > "$repo/activate-workspace-tool.sh"
  mkdir -p "$repo/bin"
  echo "#!/usr/bin/env bash" > "$repo/bin/redmine-docker-workspace"

  # .gitignore（本番と同内容をそのままコピーして使う想定だが、テストでは最小限を用意する）
  cat > "$repo/.gitignore" <<'GITIGNORE'
coverage
tmp
*.log
.idea
rubocop_output.txt
rails_test_output.txt
node_modules/
.eslintcache
.venv/
venv/
__pycache__/
.pytest_cache/
GITIGNORE

  # .gitignore経由で除外されるべき生成物
  mkdir -p "$repo/coverage"
  echo "x" > "$repo/coverage/index.html"
  mkdir -p "$repo/tmp"
  echo "x" > "$repo/tmp/scratch.txt"
  echo "x" > "$repo/app.log"
  mkdir -p "$repo/.idea"
  echo "x" > "$repo/.idea/workspace.xml"
  echo "x" > "$repo/rubocop_output.txt"
  echo "x" > "$repo/rails_test_output.txt"
  mkdir -p "$repo/node_modules/leftpad"
  echo "x" > "$repo/node_modules/leftpad/index.js"
  echo "x" > "$repo/.eslintcache"
  mkdir -p "$repo/.venv/bin"
  echo "#!/bin/sh" > "$repo/.venv/bin/python"
  mkdir -p "$repo/venv/bin"
  echo "#!/bin/sh" > "$repo/venv/bin/python"
  mkdir -p "$repo/__pycache__"
  echo "x" > "$repo/__pycache__/foo.pyc"
  mkdir -p "$repo/test/__pycache__"
  echo "x" > "$repo/test/__pycache__/bar.pyc"
  mkdir -p "$repo/.pytest_cache"
  echo "x" > "$repo/.pytest_cache/README"

  echo "$repo"
}

# README.md / README-ja.md の ## Development セクション除去を検証するための
# バリエーションを、既存のfixtureへ上書きする。
add_development_section() {
  local repo="$1"
  cat > "$repo/README.md" <<'README'
# redmine-docker-workspace-tool

## Usage

Some usage text.

## Development

Internal development notes that must not reach the public repo.
README

  cat > "$repo/README-ja.md" <<'README'
# redmine-docker-workspace-tool (ja)

## Usage

使い方。

## Development

公開リポジトリへ出てはいけない内部向けの開発メモ。
README
}
