#!/usr/bin/env bats
# test/bats/release_sync.bats
# 単体テスト: develop/scripts/make-copy-for-release.bash
# RDC #203: release-syncの改善点をopbaseから還元（除外方式・Windows環境ガード・テスト整備）
# （本チケットは00-REQUIREMENTS-2.0.md未反映のため要件タグは付与しない。詳細はRDC #203コメント参照）
#
# 本番と同じ相対ネスト（<base>/Futuremine/redmine-docker-workspace-tool_private）で疑似リポジトリを
# 構築し、実際にrsyncを実行して、同期先に期待通りのファイルが現れる/現れないことを確認する。
# rsync自体はローカルファイル操作であり外部I/Oではないため、モック化せずそのまま実行する。

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
SCRIPT="$REPO_ROOT/develop/scripts/make-copy-for-release.bash"

source "$REPO_ROOT/test/helpers/release_sync_fixture.sh"

setup() {
  WORK=$(mktemp -d)
  FIXTURE_REPO=$(build_fixture_repo "$WORK")
  TARGET="$WORK/release/redmine-docker-workspace-tool"
  # 本番の前提（同期先は公開リポジトリをclone済みのディレクトリ）に合わせ、
  # 同期先ディレクトリ自体はあらかじめ存在させておく（本スクリプトは作成しない）。
  mkdir -p "$TARGET"
}

teardown() {
  rm -rf "$WORK"
}

run_sync() {
  (cd "$FIXTURE_REPO" && bash "$SCRIPT")
}

run_sync_without_rsync() {
  (cd "$FIXTURE_REPO" && RSYNC_BIN="no-such-rsync-binary-for-test" bash "$SCRIPT")
}

# ---- 正常系: 通常ファイルの同期 ----

@test "通常ファイル(README.md)が同期先へコピーされる" {
  run run_sync
  [ "$status" -eq 0 ]
  [ -f "$TARGET/README.md" ]
}

@test "通常ファイル(LICENSE・activate-workspace-tool.sh・bin/)が同期先へコピーされる" {
  run run_sync
  [ "$status" -eq 0 ]
  [ -f "$TARGET/LICENSE" ]
  [ -f "$TARGET/activate-workspace-tool.sh" ]
  [ -f "$TARGET/bin/redmine-docker-workspace" ]
}

# ---- 異常系/除外確認: 開発専用ディレクトリ ----

@test ".git ディレクトリは同期先に存在しない" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.git" ]
}

@test ".claude ディレクトリは同期先に存在しない" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.claude" ]
}

@test "drafts ディレクトリは同期先に存在しない" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/drafts" ]
}

@test "develop ディレクトリ（本スクリプト自身を含む）は同期先に存在しない" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/develop" ]
}

@test ".vscode ディレクトリは同期先に存在しない" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.vscode" ]
}

@test ".github ディレクトリ（AI向けエージェント設定を含む）は同期先に存在しない" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.github" ]
}

# ---- 異常系/除外確認: .gitignoreで管理される実データ・生成物 ----

@test "coverage ディレクトリは除外される" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/coverage" ]
}

@test "tmp ディレクトリは除外される" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/tmp" ]
}

@test "*.log ファイルは除外される" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/app.log" ]
}

@test ".idea ディレクトリは除外される" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.idea" ]
}

@test "rubocop_output.txt・rails_test_output.txtは除外される" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/rubocop_output.txt" ]
  [ ! -e "$TARGET/rails_test_output.txt" ]
}

@test "node_modules・.eslintcacheは除外される" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/node_modules" ]
  [ ! -e "$TARGET/.eslintcache" ]
}

@test ".venv・venvディレクトリは除外される" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.venv" ]
  [ ! -e "$TARGET/venv" ]
}

@test "__pycache__・.pytest_cacheは除外される（直下・サブディレクトリとも）" {
  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/__pycache__" ]
  [ ! -e "$TARGET/test/__pycache__" ]
  [ ! -e "$TARGET/.pytest_cache" ]
}

# ---- 正常系: README の ## Development セクション除去（既存機能） ----

@test "README.md/README-ja.mdの## Developmentセクションは同期先で除去される" {
  add_development_section "$FIXTURE_REPO"
  run run_sync
  [ "$status" -eq 0 ]
  ! grep -q "## Development" "$TARGET/README.md"
  ! grep -q "## Development" "$TARGET/README-ja.md"
  grep -q "## Usage" "$TARGET/README.md"
}

# ---- 境界値: 再実行時の挙動（--deleteなし） ----

@test "再実行しても同期先限定の既存ファイルは削除されない" {
  run run_sync
  [ "$status" -eq 0 ]
  mkdir -p "$TARGET/custom"
  echo "release-side only" > "$TARGET/custom/only-in-release.txt"

  run run_sync
  [ "$status" -eq 0 ]
  [ -f "$TARGET/custom/only-in-release.txt" ]
}

@test "再実行すると更新されたファイル内容が反映される" {
  run run_sync
  [ "$status" -eq 0 ]

  echo "# updated" > "$FIXTURE_REPO/README.md"
  run run_sync
  [ "$status" -eq 0 ]
  grep -q "# updated" "$TARGET/README.md"
}

# ---- 異常系: rsyncが使えない環境（Windows環境想定） ----

@test "rsyncが使えない場合はLinux環境での実行を促すガイダンスを表示して失敗する" {
  run run_sync_without_rsync
  [ "$status" -ne 0 ]
  [[ "$output" == *"Linux"* ]]
}

@test "rsyncが使えない場合、同期は行われない（同期先にファイルが作られない）" {
  run run_sync_without_rsync
  [ "$status" -ne 0 ]
  [ ! -e "$TARGET/README.md" ]
}

# ---- 正常系: 同期先パスの算出 ----

@test "同期先は <base>/release/<_private を除いたリポジトリ名> に算出される（_private付きの誤パスへは同期しない）" {
  run run_sync
  [ "$status" -eq 0 ]
  [ -f "$TARGET/README.md" ]
  [ ! -e "$WORK/release/redmine-docker-workspace-tool_private" ]
}
