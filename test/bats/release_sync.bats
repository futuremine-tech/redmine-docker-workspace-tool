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

# 本番相当の実行（--apply）
run_sync() {
  (cd "$FIXTURE_REPO" && bash "$SCRIPT" --apply)
}

# 引数なし（dry-run）
run_sync_dry() {
  (cd "$FIXTURE_REPO" && bash "$SCRIPT")
}

run_sync_with_args() {
  (cd "$FIXTURE_REPO" && bash "$SCRIPT" "$@")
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

# ---- 境界値: 再実行時の挙動（--deleteあり） ----

@test "--apply で同期元に無い同期先のファイルが削除される" {
  run run_sync
  [ "$status" -eq 0 ]
  mkdir -p "$TARGET/custom"
  echo "release-side only" > "$TARGET/custom/only-in-release.txt"

  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/custom/only-in-release.txt" ]
}

@test "--apply でも同期先の .git は削除されない（除外指定が削除対象からも外れる）" {
  mkdir -p "$TARGET/.git"
  echo "ref: refs/heads/main" > "$TARGET/.git/HEAD"
  run run_sync
  [ "$status" -eq 0 ]
  [ -f "$TARGET/.git/HEAD" ]
}

@test "--apply でも同期先の .gitignore 対象の生成物は削除されない" {
  mkdir -p "$TARGET/coverage"
  echo "x" > "$TARGET/coverage/index.html"
  run run_sync
  [ "$status" -eq 0 ]
  [ -f "$TARGET/coverage/index.html" ]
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

# ---- dry-run（引数なし）と --apply の指定が同じであること ----

@test "引数なし（dry-run）は同期先に何もコピーしない" {
  run run_sync_dry
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/README.md" ]
  [ ! -e "$TARGET/LICENSE" ]
  [ ! -e "$TARGET/bin" ]
}

@test "引数なし（dry-run）は同期先のファイルを削除せず、deleting行と --apply の案内を表示する" {
  mkdir -p "$TARGET/custom"
  echo "release-side only" > "$TARGET/custom/only-in-release.txt"
  run run_sync_dry
  [ "$status" -eq 0 ]
  [ -f "$TARGET/custom/only-in-release.txt" ]
  [[ "$output" == *"deleting custom/only-in-release.txt"* ]]
  [[ "$output" == *"--apply"* ]]
}

@test "引数なし（dry-run）は同期先の README の ## Development セクションも変更しない" {
  add_development_section "$FIXTURE_REPO"
  run run_sync
  [ "$status" -eq 0 ]
  printf '\n## Development\n\nlocal edit\n' >> "$TARGET/README.md"
  run run_sync_dry
  [ "$status" -eq 0 ]
  grep -q "## Development" "$TARGET/README.md"
}

@test "dry-run が deleting と表示したファイルだけが --apply で削除される" {
  run run_sync
  [ "$status" -eq 0 ]
  mkdir -p "$TARGET/custom"
  echo "a" > "$TARGET/custom/a.txt"
  echo "b" > "$TARGET/stale.txt"
  mkdir -p "$TARGET/coverage"
  echo "x" > "$TARGET/coverage/keep.html"

  run run_sync_dry
  [ "$status" -eq 0 ]
  [[ "$output" == *"deleting custom/a.txt"* ]]
  [[ "$output" == *"deleting stale.txt"* ]]
  [[ "$output" != *"coverage/keep.html"* ]]

  run run_sync
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/custom/a.txt" ]
  [ ! -e "$TARGET/stale.txt" ]
  [ -f "$TARGET/coverage/keep.html" ]
}

# ---- 引数の扱い ----

@test "--help は usage を表示して成功し、同期は行わない" {
  run run_sync_with_args --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
  [[ "$output" == *"--apply"* ]]
  [ ! -e "$TARGET/README.md" ]
}

@test "未知のオプションは usage を表示して失敗し、同期は行わない" {
  run run_sync_with_args --no-such-option
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown option"* ]]
  [[ "$output" == *"Usage"* ]]
  [ ! -e "$TARGET/README.md" ]
}
