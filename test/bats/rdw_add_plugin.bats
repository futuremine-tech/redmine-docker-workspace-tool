#!/usr/bin/env bats
# test/bats/rdw_add_plugin.bats
# 結合テスト: add-plugin サブコマンド
# 根拠要件: RDC-REQ-F1201〜F1209, RDC-REQ-F0937〜F0949, RDC-REQ-F0953, RDC-REQ-F1487

source test/helpers/rdw_helpers.sh

setup() {
  WS=$(rdw_make_workspace)
  export RDC_ALLOW_MOCK=1
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" "dbdump_status=done" \
    "generate_status=done" "import_status=done" \
    "migrate_status=done" "check_status=done"
}

teardown() {
  rm -rf "$WS"
}

# ---- 引数なし ----

# RDC-REQ-F1201 / RDC-REQ-F0937: git_url 引数なしで Usage 表示して失敗終了
@test "[RDC-REQ-F0937] add-plugin: git_url 引数なしで失敗終了し Usage を表示する" {
  cd "$WS"
  run rdw add-plugin
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "usage\|git_url\|Usage"
}

# ---- --help ----

# RDC-REQ-F1206 / RDC-REQ-F0938: Usage に役割・引数・--name・--ref オプション・次手順が含まれる
@test "[RDC-REQ-F0938] add-plugin --help: Usage に役割・git_url・--name・--ref オプション・次手順が含まれる" {
  run rdw add-plugin --help
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "git_url\|<url\|git"
  echo "$output" | grep -qi "\-\-name"
  echo "$output" | grep -qi "\-\-ref"
  echo "$output" | grep -qi "migrate\|build\|next\|次"
}

# ---- 導入済み判定（冪等性・再クローン・URL 不一致） ----

# RDC-REQ-F1203(a) / RDC-REQ-F0939: URL と ref が一致し --force なしの場合は導入済みメッセージで正常終了し .rdc_state を変更しない
@test "[RDC-REQ-F0939] add-plugin: URL と ref が一致し --force なしの場合は導入済みメッセージで正常終了し .rdc_state を変更しない" {
  mkdir -p "$WS/plugins/existing_plugin" "$WS/.rdc_plugins"
  # メタデータファイルで既存情報を記録（同 URL・同 ref）
  printf 'git_url=https://example.com/existing_plugin.git\nref=\n' \
    > "$WS/.rdc_plugins/existing_plugin"
  cd "$WS"
  run rdw add-plugin https://example.com/existing_plugin.git --name existing_plugin
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "already\|導入済み\|exists"
  # migrate_status は変わっていないこと
  val=$(rdw_read_state "$WS" "migrate_status")
  [ "$val" = "done" ]
}

# RDC-REQ-F1203(b) / RDC-REQ-F0945: URL 一致・ref 不一致で --force なしは失敗終了し remove-plugin 推奨を表示する
@test "[RDC-REQ-F0945] add-plugin: URL 一致・ref 不一致で --force なしは失敗終了し remove-plugin 推奨を表示する" {
  mkdir -p "$WS/plugins/versioned_plugin" "$WS/.rdc_plugins"
  # 既存は v1.0.0 でインストール済み
  printf 'git_url=https://example.com/versioned_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/versioned_plugin"
  cd "$WS"
  # v2.0.0 を要求（ref 不一致）
  run rdw add-plugin https://example.com/versioned_plugin.git --name versioned_plugin --ref v2.0.0
  [ "$status" -ne 0 ]
  # remove-plugin の先行実行を推奨するメッセージが含まれること
  echo "$output" | grep -qi "remove-plugin\|remove_plugin"
  # --force で強行できることも案内されること
  echo "$output" | grep -qi "\-\-force\|force"
}

# RDC-REQ-F1203(b) / RDC-REQ-F0946: URL 一致・ref 不一致で --force あり → 再クローンし state を更新する
@test "[RDC-REQ-F0946] add-plugin: URL 一致・ref 不一致で --force あり → 再クローンし .rdc_state を更新する" {
  mkdir -p "$WS/plugins/versioned_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/versioned_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/versioned_plugin"
  cd "$WS"
  run rdw add-plugin https://example.com/versioned_plugin.git \
    --name versioned_plugin --ref v2.0.0 --force
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/versioned_plugin" ]
  val_migrate=$(rdw_read_state "$WS" "migrate_status")
  val_check=$(rdw_read_state "$WS" "check_status")
  [ "$val_migrate" = "pending" ]
  [ "$val_check" = "pending" ]
}

# RDC-REQ-F1203(c) / RDC-REQ-F0947: URL 不一致（別 fork）で --force なしは警告・remove-plugin 推奨・失敗終了
@test "[RDC-REQ-F0947] add-plugin: URL 不一致（別 fork）で --force なしは警告・remove-plugin 推奨・失敗終了する" {
  mkdir -p "$WS/plugins/my_plugin" "$WS/.rdc_plugins"
  # 別 URL で既存インストール済み
  printf 'git_url=https://original.example.com/my_plugin.git\nref=\n' \
    > "$WS/.rdc_plugins/my_plugin"
  cd "$WS"
  # 別 fork URL を指定
  run rdw add-plugin https://fork.example.com/my_plugin.git --name my_plugin
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "fork\|別.*リポジトリ\|different.*repo\|url\|URL\|warn\|警告"
  echo "$output" | grep -qi "remove-plugin\|remove_plugin"
}

# RDC-REQ-F1203(c) / RDC-REQ-F0948: URL 不一致で --force あり → 警告のうえ再クローンし state を更新する
@test "[RDC-REQ-F0948] add-plugin: URL 不一致で --force あり → 警告のうえ再クローンし .rdc_state を更新する" {
  mkdir -p "$WS/plugins/my_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://original.example.com/my_plugin.git\nref=\n' \
    > "$WS/.rdc_plugins/my_plugin"
  cd "$WS"
  run rdw add-plugin https://fork.example.com/my_plugin.git --name my_plugin --force
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/my_plugin" ]
  val_migrate=$(rdw_read_state "$WS" "migrate_status")
  val_check=$(rdw_read_state "$WS" "check_status")
  [ "$val_migrate" = "pending" ]
  [ "$val_check" = "pending" ]
}

# ---- 新規クローン成功 ----

# RDC-REQ-F1201 / RDC-REQ-F1205 / RDC-REQ-F0940:
# git clone 成功後にディレクトリが作成され migrate_status=pending, check_status=pending になる
@test "[RDC-REQ-F0940] add-plugin: git clone 成功後にプラグインディレクトリが作成され状態が更新される" {
  cd "$WS"
  run rdw add-plugin https://example.com/new_plugin.git --name new_plugin
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/new_plugin" ]
  val_migrate=$(rdw_read_state "$WS" "migrate_status")
  val_check=$(rdw_read_state "$WS" "check_status")
  [ "$val_migrate" = "pending" ]
  [ "$val_check" = "pending" ]
}

# ---- --name オプション ----

# RDC-REQ-F1202 / RDC-REQ-F0941: --name 指定時に指定名のディレクトリにクローンされる
@test "[RDC-REQ-F0941] add-plugin: --name 指定時に指定名のディレクトリへクローンする" {
  cd "$WS"
  run rdw add-plugin https://example.com/some_repo.git --name custom_name
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/custom_name" ]
  [ ! -d "$WS/plugins/some_repo" ]
}

# ---- URL からのプラグイン名自動導出 ----

# RDC-REQ-F1202 / RDC-REQ-F0942: --name 省略時に URL basename から .git を除いた名前でクローンされる
@test "[RDC-REQ-F0942] add-plugin: --name 省略時に URL から自動導出した名前でクローンする" {
  cd "$WS"
  run rdw add-plugin https://github.com/example/redmine_cool_plugin.git
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/redmine_cool_plugin" ]
}

# ---- git clone 失敗 ----

# RDC-REQ-F1204 / RDC-REQ-F0943: git clone 失敗時に理由を明示して失敗終了し不完全なディレクトリが残らない
@test "[RDC-REQ-F0943] add-plugin: git clone 失敗時に失敗終了し不完全なディレクトリが残存しない" {
  export RDC_MOCK_GIT_CLONE_FAIL=1
  cd "$WS"
  run rdw add-plugin https://example.com/nonexistent.git --name nonexistent
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "fail\|失敗\|error\|clone"
  [ ! -d "$WS/plugins/nonexistent" ]
}

# ---- 完了後 status 自動表示 ----

# RDC-DESIGN: 新規クローン成功後にステップ状態一覧と次アクション案内が自動表示される
@test "[RDC-DESIGN] add-plugin: 新規クローン成功後にステップ状態一覧と次アクション案内が自動表示される" {
  cd "$WS"
  run rdw add-plugin https://example.com/new_plugin2.git --name new_plugin2
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Steps:"
  echo "$output" | grep -q -- "--- Next Action ---"
}

# ---- --ref オプション ----

# RDC-REQ-F1207 / RDC-REQ-F0944: --ref 指定時に成功しディレクトリが作成され状態が更新される
@test "[RDC-REQ-F0944] add-plugin: --ref 指定時に成功しプラグインディレクトリが作成され状態が更新される" {
  cd "$WS"
  run rdw add-plugin https://example.com/versioned_plugin.git --name versioned_plugin --ref v2.1.0
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/versioned_plugin" ]
  val_migrate=$(rdw_read_state "$WS" "migrate_status")
  val_check=$(rdw_read_state "$WS" "check_status")
  [ "$val_migrate" = "pending" ]
  [ "$val_check" = "pending" ]
}

# RDC-REQ-F1207 / RDC-REQ-F0944: --ref と --name の同時指定が正しく動作する
@test "[RDC-REQ-F0944b] add-plugin: --ref と --name を同時指定した場合に指定名・指定バージョンでクローンする" {
  cd "$WS"
  run rdw add-plugin https://example.com/some_repo.git --name my_plugin_alias --ref v1.0.0
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/my_plugin_alias" ]
  [ ! -d "$WS/plugins/some_repo" ]
}

# RDC-REQ-F1207: --ref 省略時は通常クローン（デフォルトブランチ）が成功する（F0940 で兼ねるが明示）
@test "[RDC-REQ-F1207] add-plugin: --ref 省略時はデフォルトブランチでクローンし成功する" {
  cd "$WS"
  run rdw add-plugin https://example.com/no_ref_plugin.git --name no_ref_plugin
  [ "$status" -eq 0 ]
  [ -d "$WS/plugins/no_ref_plugin" ]
}

# ---- 未追跡プラグインの管理下採用（ケース d） ----

# RDC-REQ-F1203(d) / RDC-REQ-F0949:
# サイドカーなし（手動配置等）→ ディレクトリ保持のままサイドカー書き込みで管理下採用
# migrate_status・check_status は変更せず、plugins_last_changed が記録される
@test "[RDC-REQ-F0949] add-plugin: サイドカーなし（手動配置等）はディレクトリを削除せずサイドカーを書き込んで管理下に採用する" {
  mkdir -p "$WS/plugins/manual_plugin"
  # サイドカーファイルを意図的に置かない（手動 git clone や rsync コピーを模擬）
  touch "$WS/plugins/manual_plugin/init.rb"
  cd "$WS"
  run rdw add-plugin https://example.com/manual_plugin.git --name manual_plugin
  [ "$status" -eq 0 ]
  # ディレクトリが削除されていないこと
  [ -d "$WS/plugins/manual_plugin" ]
  # 既存ファイルが保持されていること
  [ -f "$WS/plugins/manual_plugin/init.rb" ]
  # メタデータファイルが書き込まれていること
  [ -f "$WS/.rdc_plugins/manual_plugin" ]
  grep -q "git_url=https://example.com/manual_plugin.git" "$WS/.rdc_plugins/manual_plugin"
  # migrate_status・check_status は変更されていないこと（内容は変わっていないため）
  val_migrate=$(rdw_read_state "$WS" "migrate_status")
  val_check=$(rdw_read_state "$WS" "check_status")
  [ "$val_migrate" = "done" ]
  [ "$val_check" = "done" ]
  # 採用完了メッセージが含まれること
  echo "$output" | grep -qi "adopt\|採用\|tracked\|管理下\|registered"
}

# RDC-REQ-F1203(d) (RDC #211): --force なしの採用時、実際に置き換えたい場合は --force
# で再実行する必要がある旨の警告が表示される
@test "[RDC-REQ-F1203] add-plugin: サイドカーなし・--force なしの採用時、--force での再実行を案内する警告を表示する" {
  mkdir -p "$WS/plugins/manual_plugin2"
  touch "$WS/plugins/manual_plugin2/init.rb"
  cd "$WS"
  run rdw add-plugin https://example.com/manual_plugin2.git --name manual_plugin2
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi -- "--force"
}

# RDC-REQ-F1203(d) (RDC #211): --force あり時は (b)(c) と同様に既存ディレクトリを削除して
# 再クローンし、追跡情報・.rdc_state（migrate_status/check_status=pending）を更新する
@test "[RDC-REQ-F1203] add-plugin: サイドカーなし・--force ありは既存ディレクトリを削除して再クローンし .rdc_state を更新する" {
  mkdir -p "$WS/plugins/manual_plugin3"
  touch "$WS/plugins/manual_plugin3/stale_marker"
  cd "$WS"
  run rdw add-plugin https://example.com/manual_plugin3.git --name manual_plugin3 --force
  [ "$status" -eq 0 ]
  # 既存ファイルは再クローンにより残っていないこと（モックのクローンはディレクトリを作るのみ）
  [ ! -f "$WS/plugins/manual_plugin3/stale_marker" ]
  # サイドカーファイルが書き込まれていること
  [ -f "$WS/.rdc_plugins/manual_plugin3" ]
  grep -q "git_url=https://example.com/manual_plugin3.git" "$WS/.rdc_plugins/manual_plugin3"
  # migrate_status・check_status が pending へ更新されていること
  val_migrate=$(rdw_read_state "$WS" "migrate_status")
  val_check=$(rdw_read_state "$WS" "check_status")
  [ "$val_migrate" = "pending" ]
  [ "$val_check" = "pending" ]
}

# ---- plugins_last_changed の記録 ----

# RDC-REQ-F1209 / RDC-REQ-F0953: 新規クローン成功時に plugins_last_changed が .rdc_state に記録される
@test "[RDC-REQ-F0953] add-plugin: 新規クローン成功時に plugins_last_changed が .rdc_state に記録される" {
  cd "$WS"
  run rdw add-plugin https://example.com/new_plugin3.git --name new_plugin3
  [ "$status" -eq 0 ]
  val=$(rdw_read_state "$WS" "plugins_last_changed")
  [ -n "$val" ]
}

# ---- 版情報の記録 (RDC-REQ-F1479) ----
# ローカルのgitリポジトリを file:// URL でクローンして実際の git で検証する
# （file:// でないと --depth が無視される）。git・RDC_ALLOW_MOCK のモックは使わない。

_f1479_make_repo() {
  F1479_REPO="$BATS_TEST_TMPDIR/src_repo"
  git init -q -b main "$F1479_REPO"
  git -C "$F1479_REPO" -c user.email=t@example.com -c user.name=t \
    commit -q --allow-empty -m "first"
}

_f1479_commit() {
  git -C "$F1479_REPO" -c user.email=t@example.com -c user.name=t \
    commit -q --allow-empty -m "$1"
}

_f1479_sidecar_version() {
  grep "^version=" "$WS/.rdc_plugins/$1" | cut -d= -f2-
}

# RDC-REQ-F1479: --ref にタグを指定した場合、そのタグ名が version= へ記録される
@test "[RDC-REQ-F1479] add-plugin: タグを --ref 指定すると version= へタグ名を記録する" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  git -C "$F1479_REPO" tag v1.2.0
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name tagged_plugin --ref v1.2.0
  [ "$status" -eq 0 ]
  [ "$(_f1479_sidecar_version tagged_plugin)" = "v1.2.0" ]
  # 既存キーの書式は変わらない
  grep -qx "git_url=file://$F1479_REPO" "$WS/.rdc_plugins/tagged_plugin"
  grep -qx "ref=v1.2.0" "$WS/.rdc_plugins/tagged_plugin"
}

# RDC-REQ-F1479: ref 省略時、デフォルトブランチのHEADにタグが付いていればタグ名を記録する
@test "[RDC-REQ-F1479] add-plugin: ref 省略でHEADにタグが一致する場合は version= へタグ名を記録する" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  git -C "$F1479_REPO" tag v3.0.0
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name head_tagged_plugin
  [ "$status" -eq 0 ]
  [ "$(_f1479_sidecar_version head_tagged_plugin)" = "v3.0.0" ]
}

# RDC-REQ-F1479: HEADに一致するタグが無い場合は短縮コミットハッシュを記録する
@test "[RDC-REQ-F1479] add-plugin: 一致するタグが無い場合は version= へ短縮コミットハッシュを記録する" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  git -C "$F1479_REPO" tag v0.1.0
  _f1479_commit "second"   # タグより新しいコミット（HEADにタグは無い）
  expected=$(git -C "$F1479_REPO" rev-parse --short HEAD)
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name untagged_plugin
  [ "$status" -eq 0 ]
  [ "$(_f1479_sidecar_version untagged_plugin)" = "$expected" ]
}

# RDC-REQ-F1479: 1つのコミットに複数のタグが付く場合は、そのうち1つが記録される
@test "[RDC-REQ-F1479] add-plugin: 同一コミットに複数のタグが付く場合はいずれか1つを記録する" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  git -C "$F1479_REPO" tag v1.0.0
  git -C "$F1479_REPO" tag v1.0.0-stable
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name multi_tag_plugin
  [ "$status" -eq 0 ]
  v=$(_f1479_sidecar_version multi_tag_plugin)
  [ "$v" = "v1.0.0" ] || [ "$v" = "v1.0.0-stable" ]
}

# RDC-REQ-F1479: --force による再クローンで version= が新しい版へ更新される
@test "[RDC-REQ-F1479] add-plugin: --force で再クローンすると version= が更新される" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  git -C "$F1479_REPO" tag v1.0.0
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name upgrade_plugin --ref v1.0.0
  [ "$status" -eq 0 ]
  [ "$(_f1479_sidecar_version upgrade_plugin)" = "v1.0.0" ]
  _f1479_commit "second"
  git -C "$F1479_REPO" tag v2.0.0
  run rdw add-plugin "file://$F1479_REPO" --name upgrade_plugin --ref v2.0.0 --force
  [ "$status" -eq 0 ]
  [ "$(_f1479_sidecar_version upgrade_plugin)" = "v2.0.0" ]
  [ "$(grep -c '^version=' "$WS/.rdc_plugins/upgrade_plugin")" -eq 1 ]
}

# RDC-REQ-F1479: 版情報を取得できない場合（.git が無い）でも add-plugin は成功し version= は書かれない
@test "[RDC-REQ-F1479] add-plugin: 版情報を取得できなくても成功し version= を書かない" {
  # setup で RDC_ALLOW_MOCK=1（clone は mkdir のみで .git が無い）
  cd "$WS"
  run rdw add-plugin https://example.com/no_git_plugin.git --name no_git_plugin
  [ "$status" -eq 0 ]
  [ -f "$WS/.rdc_plugins/no_git_plugin" ]
  ! grep -q "^version=" "$WS/.rdc_plugins/no_git_plugin"
  grep -qx "git_url=https://example.com/no_git_plugin.git" "$WS/.rdc_plugins/no_git_plugin"
}

# RDC-REQ-F1479: 採用ケース（既存ディレクトリ、--force なし）では version= を記録しない
@test "[RDC-REQ-F1479] add-plugin: 管理下採用（untracked・--force なし）では version= を記録しない" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  git -C "$F1479_REPO" tag v1.0.0
  mkdir -p "$WS/plugins/adopted_plugin"
  touch "$WS/plugins/adopted_plugin/init.rb"
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name adopted_plugin --ref v1.0.0
  [ "$status" -eq 0 ]
  [ -f "$WS/.rdc_plugins/adopted_plugin" ]
  ! grep -q "^version=" "$WS/.rdc_plugins/adopted_plugin"
  grep -qx "ref=v1.0.0" "$WS/.rdc_plugins/adopted_plugin"
}

# ---- URL・ref 一致（ケース a）での --force 再クローン (RDC-REQ-F1487) ----

# RDC-REQ-F1487: URL・ref 一致 + --force なしは既存動作（ディレクトリ・サイドカー・状態を変更しない）
@test "[RDC-REQ-F1487] add-plugin: URL・ref 一致で --force なしはディレクトリ・サイドカーを変更しない" {
  mkdir -p "$WS/plugins/match_plugin" "$WS/.rdc_plugins"
  touch "$WS/plugins/match_plugin/stale_marker"
  printf 'git_url=https://example.com/match_plugin.git\nref=\n' > "$WS/.rdc_plugins/match_plugin"
  cd "$WS"
  run rdw add-plugin https://example.com/match_plugin.git --name match_plugin
  [ "$status" -eq 0 ]
  [ -f "$WS/plugins/match_plugin/stale_marker" ]
  [ "$(cat "$WS/.rdc_plugins/match_plugin")" = "$(printf 'git_url=https://example.com/match_plugin.git\nref=')" ]
  [ -z "$(rdw_read_state "$WS" "plugins_last_changed")" ]
}

# RDC-REQ-F1487: URL・ref 一致（ref 省略同士）でも --force で削除して再クローンし状態を更新する
@test "[RDC-REQ-F1487] add-plugin: URL・ref 一致（ref 省略）でも --force で再クローンし .rdc_state を更新する" {
  mkdir -p "$WS/plugins/match_plugin" "$WS/.rdc_plugins"
  touch "$WS/plugins/match_plugin/stale_marker"
  printf 'git_url=https://example.com/match_plugin.git\nref=\n' > "$WS/.rdc_plugins/match_plugin"
  cd "$WS"
  run rdw add-plugin https://example.com/match_plugin.git --name match_plugin --force
  [ "$status" -eq 0 ]
  [ -z "$(echo "$output" | grep -i "Nothing to do")" ]
  [ ! -f "$WS/plugins/match_plugin/stale_marker" ]
  [ -d "$WS/plugins/match_plugin" ]
  grep -qx "git_url=https://example.com/match_plugin.git" "$WS/.rdc_plugins/match_plugin"
  [ "$(rdw_read_state "$WS" "migrate_status")" = "pending" ]
  [ "$(rdw_read_state "$WS" "check_status")" = "pending" ]
  [ -n "$(rdw_read_state "$WS" "plugins_last_changed")" ]
}

# RDC-REQ-F1487: URL・ref 一致（ref 指定同士）でも --force で再クローンされる
@test "[RDC-REQ-F1487] add-plugin: URL・ref 一致（ref 指定）でも --force で再クローンし追跡情報を維持する" {
  mkdir -p "$WS/plugins/match_ref_plugin" "$WS/.rdc_plugins"
  touch "$WS/plugins/match_ref_plugin/stale_marker"
  printf 'git_url=https://example.com/match_ref_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/match_ref_plugin"
  cd "$WS"
  run rdw add-plugin https://example.com/match_ref_plugin.git \
    --name match_ref_plugin --ref v1.0.0 --force
  [ "$status" -eq 0 ]
  [ ! -f "$WS/plugins/match_ref_plugin/stale_marker" ]
  grep -qx "ref=v1.0.0" "$WS/.rdc_plugins/match_ref_plugin"
  [ "$(rdw_read_state "$WS" "migrate_status")" = "pending" ]
}

# RDC-REQ-F1487: 版情報なしのサイドカー（記録導入前に追加）に --force を指定すると再クローン後に version= が記録される
@test "[RDC-REQ-F1487] add-plugin: version= の無いサイドカーに --force を指定すると再クローン後に version= を記録する" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  git -C "$F1479_REPO" tag v1.0.0
  mkdir -p "$WS/plugins/legacy_plugin" "$WS/.rdc_plugins"
  printf 'git_url=file://%s\nref=\n' "$F1479_REPO" > "$WS/.rdc_plugins/legacy_plugin"
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name legacy_plugin --force
  [ "$status" -eq 0 ]
  [ "$(_f1479_sidecar_version legacy_plugin)" = "v1.0.0" ]
  [ "$(grep -c '^version=' "$WS/.rdc_plugins/legacy_plugin")" -eq 1 ]
}

# RDC-REQ-F1487: ref 省略のプラグインを --force で最新内容へ取り直せる（版情報が更新される）
@test "[RDC-REQ-F1487] add-plugin: ref 省略のプラグインを --force で最新内容へ取り直し version= を更新する" {
  unset RDC_ALLOW_MOCK
  _f1479_make_repo
  cd "$WS"
  run rdw add-plugin "file://$F1479_REPO" --name latest_plugin
  [ "$status" -eq 0 ]
  old=$(_f1479_sidecar_version latest_plugin)
  _f1479_commit "second"
  run rdw add-plugin "file://$F1479_REPO" --name latest_plugin --force
  [ "$status" -eq 0 ]
  new=$(_f1479_sidecar_version latest_plugin)
  [ "$new" = "$(git -C "$F1479_REPO" rev-parse --short HEAD)" ]
  [ "$new" != "$old" ]
}

# RDC-REQ-F1487: --force 再クローンで git clone が失敗した場合は失敗終了し、不完全なディレクトリが残らない
@test "[RDC-REQ-F1487] add-plugin: URL・ref 一致の --force 再クローンで git clone が失敗した場合は失敗終了する" {
  mkdir -p "$WS/plugins/match_fail_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/match_fail_plugin.git\nref=\n' \
    > "$WS/.rdc_plugins/match_fail_plugin"
  export RDC_MOCK_GIT_CLONE_FAIL=1
  cd "$WS"
  run rdw add-plugin https://example.com/match_fail_plugin.git --name match_fail_plugin --force
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "fail\|失敗\|error\|clone"
  [ ! -d "$WS/plugins/match_fail_plugin" ]
}
