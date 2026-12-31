#!/usr/bin/env bats
# test/bats/rdw_upgrade_db.bats
# 結合テスト: upgrade-db サブコマンド
# 根拠要件: RDC-REQ-F1502〜RDC-REQ-F1512
# 設計: develop/docs/1P-DESIGN-F1502-upgrade-db.md
#
# RDC_ALLOW_MOCK=1 の下で実行する。この場合、dump の取得は空ファイルの作成、DBボリュームの削除と
# dump のリストアは実Dockerを呼ばずにスキップされる。後戻り不可の区間での失敗は
# RDC_MOCK_UPGRADE_DB_FAIL_STEP（dump または restore）で再現する。
# 実Dockerでのデータ保持の確認は、TEST-MATRIX.md の手動項目として別途実施する。

source test/helpers/rdw_helpers.sh

setup() {
  WS=$(rdw_make_workspace)
  OUTSIDE=$(mktemp -d)
  export DB_PASSWORD=test_password
  export RDC_ALLOW_MOCK=1
  export RDC_MOCK_SKIP_IMAGE_EXTRACT=1
  export RDC_THEMES_CONTAINER_PATH=/usr/src/redmine/themes
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" "dbdump_status=done" \
    "generate_status=pending"
}

teardown() {
  unset DB_PASSWORD RDC_ALLOW_MOCK RDC_MOCK_SKIP_IMAGE_EXTRACT RDC_THEMES_CONTAINER_PATH || true
  unset RDC_MOCK_UPGRADE_DB_FAIL_STEP RDC_MOCK_REDMINE_RUNNING || true
  rm -rf "$WS" "$OUTSIDE"
}

# ---- ヘルパー ----

# generate を実行して前提状態（generate_status=done、postgres_image_tag の記録、docker-compose.yml）を作る
_gen() {
  ( cd "$WS" && rdw generate "$@" > /dev/null )
}

# .rdc_state のキーを設定する（既存行は置き換える）
_set_state() {
  sed -i "/^${1}=/d" "$WS/.rdc_state"
  echo "${1}=${2}" >> "$WS/.rdc_state"
}

# prepare-db 以降が完了した状態にする
_mark_done() {
  _set_state import_status done
  _set_state migrate_status done
  _set_state check_status done
}

# 変更が無いことの確認用: docker-compose.yml・.rdc_state・dbdump/ の内容を連結したハッシュ
_snapshot() {
  ( cd "$WS" && sha256sum docker-compose.yml .rdc_state 2>/dev/null; ls -1 dbdump 2>/dev/null )
}

# 最新の upgrade-db の dump のパスを返す
_upgrade_dump() {
  ls -1 "$WS"/dbdump/upgrade_db_from_*.dump 2>/dev/null | head -1
}

# db サービスの image: 行とマウント行
_compose_image() { grep -E '^    image: postgres:' "$WS/docker-compose.yml"; }
_compose_mount() { grep -E '^      - db_data:' "$WS/docker-compose.yml"; }

# 17-alpine で generate 済み・prepare-db 完了済みのワークスペースを作る
_ready_done() {
  _gen --postgres-tag "${1:-17-alpine}"
  _mark_done
}

# 17-alpine で generate 済み・prepare-db 未実施のワークスペースを作る
_ready_not_imported() {
  _gen --postgres-tag "${1:-17-alpine}"
}

# ---- F1502: 指定したタグへ移行する ----

# RDC-REQ-F1502: import_status が done の場合、compose のイメージ行・マウント先と記録が新タグへ更新される
@test "[RDC-REQ-F1502] upgrade-db: import_status が done の移行で、イメージ行・マウント先・postgres_image_tag が更新される" {
  _ready_done 17-alpine
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  _compose_image | grep -qx '    image: postgres:18-alpine'
  _compose_mount | grep -qx '      - db_data:/var/lib/postgresql'
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:18-alpine" ]
}

# RDC-REQ-F1502: import_status が done でない場合も、compose のイメージ行・マウント先と記録が更新される
@test "[RDC-REQ-F1502] upgrade-db: import_status が done でない場合も、イメージ行・マウント先・postgres_image_tag が更新される" {
  _ready_not_imported 17-alpine
  cd "$WS"
  run rdw upgrade-db --postgres-tag 16-alpine < /dev/null
  [ "$status" -eq 0 ]
  _compose_image | grep -qx '    image: postgres:16-alpine'
  _compose_mount | grep -qx '      - db_data:/var/lib/postgresql/data'
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:16-alpine" ]
}

# RDC-REQ-F1502: --postgres-tag=TAG 形式も受け付ける
@test "[RDC-REQ-F1502] upgrade-db: --postgres-tag=TAG 形式も受け付ける" {
  _ready_not_imported 17-alpine
  cd "$WS"
  run rdw upgrade-db --postgres-tag=16 < /dev/null
  [ "$status" -eq 0 ]
  _compose_image | grep -qx '    image: postgres:16'
}

# RDC-REQ-F1502: 不正なタグ（先頭が数字でない latest 等を含む）は失敗終了し、何も変更しない
@test "[RDC-REQ-F1502] upgrade-db: 不正なタグは失敗終了し、何も変更しない" {
  _ready_done 17-alpine
  cd "$WS"
  local before bad
  before=$(_snapshot)
  for bad in "" "a:b" "a/b" "a b" 'a$b' 'a"b' ".x" "-x" "latest" "alpine" "bookworm" "trixie" "alpine3.25"; do
    run rdw upgrade-db --force --postgres-tag "$bad" < /dev/null
    [ "$status" -ne 0 ] || { echo "accepted: '$bad'"; false; }
    echo "$output" | grep -q -- "--postgres-tag" || { echo "no guidance for: '$bad'"; echo "$output"; false; }
    [ "$(_snapshot)" = "$before" ] || { echo "changed by: '$bad'"; false; }
  done
}

# RDC-REQ-F1502: 129文字以上のタグは拒否し、128文字は受理する
@test "[RDC-REQ-F1502] upgrade-db: タグは128文字まで受理し129文字は拒否する" {
  _ready_not_imported 17-alpine
  cd "$WS"
  local t128 t129
  t128="1$(printf 'a%.0s' $(seq 1 127))"
  t129="${t128}a"
  run rdw upgrade-db --postgres-tag "$t129" < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q -- "--postgres-tag"
  run rdw upgrade-db --postgres-tag "$t128" < /dev/null
  [ "$status" -eq 0 ]
  _compose_image | grep -qx "    image: postgres:${t128}"
}

# RDC-REQ-F1502: db サービスのイメージ行とマウント先以外は書き換え前後で変化しない
@test "[RDC-REQ-F1502] upgrade-db: docker-compose.yml の db のイメージ行・マウント先以外は変化しない" {
  _ready_not_imported 17-alpine
  cp "$WS/docker-compose.yml" "$BATS_TEST_TMPDIR/compose.before"
  cd "$WS"
  run rdw upgrade-db --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  local changed
  changed=$(diff "$BATS_TEST_TMPDIR/compose.before" "$WS/docker-compose.yml" | grep -c '^[<>]')
  [ "$changed" -eq 4 ]
  diff "$BATS_TEST_TMPDIR/compose.before" "$WS/docker-compose.yml" | grep -q '^> *image: postgres:18-alpine$'
  diff "$BATS_TEST_TMPDIR/compose.before" "$WS/docker-compose.yml" | grep -q '^> *- db_data:/var/lib/postgresql$'
}

# RDC-REQ-F1502: 書き換え対象（db のイメージ行・db_data のマウント行）が無い場合は、何も変更せず失敗終了する
@test "[RDC-REQ-F1502] upgrade-db: db_data のマウント行が無い場合は dump 取得より前に失敗終了し、何も変更しない" {
  _ready_done 17-alpine
  sed -i '/^      - db_data:/d' "$WS/docker-compose.yml"
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "db_data"
  [ "$(_snapshot)" = "$before" ]
}

@test "[RDC-REQ-F1502] upgrade-db: db のイメージ行が無い場合は dump 取得より前に失敗終了し、何も変更しない" {
  _ready_done 17-alpine
  sed -i '/^    image: postgres:/d' "$WS/docker-compose.yml"
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "image"
  [ "$(_snapshot)" = "$before" ]
}

# RDC-REQ-F1502: 17以下は data 配下、18以上は /var/lib/postgresql にマウントされる
@test "[RDC-REQ-F1502] upgrade-db: 移行先のメジャーバージョンに応じてマウント先が切り替わる" {
  _ready_not_imported 17-alpine
  cd "$WS"
  run rdw upgrade-db --postgres-tag 18.1-trixie < /dev/null
  [ "$status" -eq 0 ]
  _compose_mount | grep -qx '      - db_data:/var/lib/postgresql'
  run rdw upgrade-db --postgres-tag 16 < /dev/null
  [ "$status" -eq 0 ]
  _compose_mount | grep -qx '      - db_data:/var/lib/postgresql/data'
}

# RDC-REQ-F1502: --help の内容と、全体ヘルプ・未知サブコマンド時の一覧への記載
@test "[RDC-REQ-F1502] upgrade-db --help: オプションとDBデータを置き換える旨が記載される（ワークスペース外でも動作）" {
  cd "$OUTSIDE"
  run rdw upgrade-db --help
  [ "$status" -eq 0 ]
  echo "$output" | grep -q -- "--postgres-tag"
  echo "$output" | grep -q -- "--restore"
  echo "$output" | grep -q -- "--force"
}

@test "[RDC-REQ-F1502] 全体ヘルプと未知サブコマンドのエラー一覧に upgrade-db が含まれる" {
  run rdw --help
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "upgrade-db"
  run rdw no-such-subcommand
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "upgrade-db"
}

# ---- F1503・F1504: 事前条件 ----

# RDC-REQ-F1503: generate が完了していない場合は失敗終了し、generate を案内する
@test "[RDC-REQ-F1503] upgrade-db: generate 未完了の場合は失敗終了し、generate を案内する" {
  cd "$WS"
  local before
  before=$(cat .rdc_state)
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "redmine-docker-workspace generate"
  [ "$(cat .rdc_state)" = "$before" ]
  [ ! -f docker-compose.yml ]
}

@test "[RDC-REQ-F1503] upgrade-db --restore: generate 未完了の場合も失敗終了し、generate を案内する" {
  touch "$WS/dbdump/upgrade_db_from_17-alpine_20260101-000000.dump"
  cd "$WS"
  run rdw upgrade-db --force --restore "$WS/dbdump/upgrade_db_from_17-alpine_20260101-000000.dump" < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "redmine-docker-workspace generate"
}

# RDC-REQ-F1504: Redmine コンテナ実行中は失敗終了し、docker compose down と upgrade-db の再実行を案内する
@test "[RDC-REQ-F1504] upgrade-db: Redmine 実行中は失敗終了し、docker compose down と upgrade-db の再実行を案内する" {
  _ready_done 17-alpine
  cd "$WS"
  local before
  before=$(_snapshot)
  RDC_MOCK_REDMINE_RUNNING=true run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "docker compose down"
  echo "$output" | grep -q "retry 'upgrade-db'"
  ! echo "$output" | grep -q "retry 'prepare-db'"
  [ "$(_snapshot)" = "$before" ]
}

@test "[RDC-REQ-F1504] upgrade-db --restore: Redmine 実行中は失敗終了し、何も変更しない" {
  _ready_done 17-alpine
  touch "$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump"
  cd "$WS"
  local before
  before=$(_snapshot)
  RDC_MOCK_REDMINE_RUNNING=true run rdw upgrade-db --force --restore "$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump" < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "docker compose down"
  [ "$(_snapshot)" = "$before" ]
}

# RDC-REQ-F1504: prepare-db の失敗メッセージは、これまでどおり prepare-db の再実行を案内する（回帰確認）
@test "[RDC-REQ-F1504] prepare-db: Redmine 実行中の失敗メッセージは prepare-db の再実行を案内する" {
  _ready_done 17-alpine
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=true run rdw prepare-db --fresh-db --force < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "retry 'prepare-db'"
}

# ---- F1505: 記録済みと同じタグ ----

# RDC-REQ-F1505: 記録済みと同じタグを指定すると、変更不要として正常終了し、何も変更しない
@test "[RDC-REQ-F1505] upgrade-db: 記録済みと同じタグは変更不要として正常終了し、何も変更しない" {
  _ready_done 17-alpine
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --postgres-tag 17-alpine < /dev/null
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "変更不要"
  [ "$(_snapshot)" = "$before" ]
  [ -z "$(_upgrade_dump)" ]
}

# RDC-REQ-F1505: ベースOS差のみ（14 と 14-alpine）は不一致として通常の移行経路で処理する
@test "[RDC-REQ-F1505] upgrade-db: 14 から 14-alpine（ベースOS差のみ）は不一致として移行する" {
  _ready_done 14
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 14-alpine < /dev/null
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "変更不要"
  _compose_image | grep -qx '    image: postgres:14-alpine'
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:14-alpine" ]
  [ -n "$(_upgrade_dump)" ]
}

# RDC-REQ-F1505: 記録が無く generate 済みのワークスペースは postgres:14-alpine とみなされる
@test "[RDC-REQ-F1505] upgrade-db: 記録が無い generate 済みは postgres:14-alpine とみなし、14-alpine の指定は変更不要になる" {
  _ready_done 14-alpine
  sed -i '/^postgres_image_tag=/d' "$WS/.rdc_state"
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --postgres-tag 14-alpine < /dev/null
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "変更不要"
  [ "$(_snapshot)" = "$before" ]
}

@test "[RDC-REQ-F1505] upgrade-db: 記録が無い generate 済みに 17-alpine を指定すると、14-alpine から移行する" {
  _ready_done 14-alpine
  sed -i '/^postgres_image_tag=/d' "$WS/.rdc_state"
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 17-alpine < /dev/null
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "変更不要"
  [ -n "$(_upgrade_dump)" ]
  basename "$(_upgrade_dump)" | grep -qE '^upgrade_db_from_14-alpine_[0-9]{8}-[0-9]{6}\.dump$'
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:17-alpine" ]
}

# ---- F1506: import_status が done でない場合 ----

# RDC-REQ-F1506: dump を作らず、タグの更新のみで正常終了する
@test "[RDC-REQ-F1506] upgrade-db: import_status が done でない場合は dump を作らずタグの更新のみで正常終了する" {
  _ready_not_imported 17-alpine
  cd "$WS"
  run rdw upgrade-db --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  [ -z "$(_upgrade_dump)" ]
  [ -z "$(ls -A "$WS/dbdump")" ]
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:18-alpine" ]
}

# RDC-REQ-F1506: 非対話環境で --force なしでも、確認なしに成功する
@test "[RDC-REQ-F1506] upgrade-db: import_status が done でない場合は、非対話環境で --force なしでも確認なしに成功する" {
  _ready_not_imported 17-alpine
  cd "$WS"
  run rdw upgrade-db --postgres-tag 16-alpine < /dev/null
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -qi "proceed"
}

# RDC-REQ-F1509: import_status が done でない経路では、各状態が変化しない
@test "[RDC-REQ-F1509] upgrade-db: import_status が done でない経路では migrate_status・check_status・import_status が変化しない" {
  _ready_not_imported 17-alpine
  _set_state migrate_status done
  _set_state check_status done
  _set_state import_status pending
  cd "$WS"
  run rdw upgrade-db --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" migrate_status)" = "done" ]
  [ "$(rdw_read_state "$WS" check_status)" = "done" ]
  [ "$(rdw_read_state "$WS" import_status)" = "pending" ]
}

# ---- F1507: 破壊的操作確認 ----

# RDC-REQ-F1507: --force 指定で確認なしに移行が進む
@test "[RDC-REQ-F1507] upgrade-db: import_status が done で --force を指定すると確認なしに移行が進む" {
  _ready_done 17-alpine
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:18-alpine" ]
}

# RDC-REQ-F1507: 非対話環境かつ --force なしは、確認なしに失敗終了し、何も変更しない
@test "[RDC-REQ-F1507] upgrade-db: import_status が done で非対話かつ --force なしは失敗終了し、--force を案内して何も変更しない" {
  _ready_done 17-alpine
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q -- "--force"
  [ "$(_snapshot)" = "$before" ]
  [ -z "$(_upgrade_dump)" ]
}

# RDC-REQ-F1507: check_status が done でなくても、import_status が done なら確認の対象になる
@test "[RDC-REQ-F1507] upgrade-db: check_status が done でなくても import_status が done なら確認の対象になる" {
  _ready_done 17-alpine
  _set_state check_status pending
  _set_state migrate_status pending
  cd "$WS"
  run rdw upgrade-db --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q -- "--force"
}

# ---- F1508: 論理バックアップ ----

# RDC-REQ-F1508: dbdump/upgrade_db_from_<旧タグ>_<日時>.dump が作成される
@test "[RDC-REQ-F1508] upgrade-db: 移行前に dbdump/upgrade_db_from_<旧タグ>_<日時>.dump を作成する" {
  _ready_done 17-alpine
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  local dump
  dump=$(_upgrade_dump)
  [ -n "$dump" ]
  basename "$dump" | grep -qE '^upgrade_db_from_17-alpine_[0-9]{8}-[0-9]{6}\.dump$'
  ! basename "$dump" | grep -q '^dbdump_'
}

# RDC-REQ-F1508: dump 取得に失敗した場合は、何も変更せず中止し、--restore を案内しない
@test "[RDC-REQ-F1508] upgrade-db: dump 取得に失敗した場合は何も変更せず中止し、--restore を案内しない" {
  _ready_done 17-alpine
  cd "$WS"
  local before
  before=$(_snapshot)
  RDC_MOCK_UPGRADE_DB_FAIL_STEP=dump run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "pg_dump"
  [ "$(_snapshot)" = "$before" ]
  [ -z "$(_upgrade_dump)" ]
  ! echo "$output" | grep -q -- "--restore"
}

# RDC-REQ-F1508: 記録済みイメージが postgres: で始まらない場合は、dump 取得より前に失敗終了する
@test "[RDC-REQ-F1508] upgrade-db: 記録済みイメージが postgres: で始まらない場合は dump 取得より前に失敗終了する" {
  _ready_done 17-alpine
  _set_state postgres_image_tag "custom/pg:17"
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "postgres:"
  [ "$(_snapshot)" = "$before" ]
}

# ---- F1509: 状態 ----

# RDC-REQ-F1509: 成功すると migrate_status・check_status が pending になり、再実行が案内される
@test "[RDC-REQ-F1509] upgrade-db: 移行に成功すると migrate_status・check_status が pending になり、再実行が案内される" {
  _ready_done 17-alpine
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" migrate_status)" = "pending" ]
  [ "$(rdw_read_state "$WS" check_status)" = "pending" ]
  [ "$(rdw_read_state "$WS" import_status)" = "done" ]
  echo "$output" | grep -q "migrate"
  echo "$output" | grep -q "docker compose build"
}

# RDC-REQ-F1509: リストア失敗時は、migrate_status・check_status が pending で、--restore による復旧方法が案内される
@test "[RDC-REQ-F1509] upgrade-db: リストアに失敗した場合は pending になり、dump のパスと --restore による復旧方法が案内される" {
  _ready_done 17-alpine
  cd "$WS"
  RDC_MOCK_UPGRADE_DB_FAIL_STEP=restore run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  local dump
  dump=$(_upgrade_dump)
  [ -n "$dump" ]
  echo "$output" | grep -q -- "upgrade-db --restore"
  echo "$output" | grep -qF "$dump"
  ! echo "$output" | grep -q "generate --postgres-tag"
  [ "$(rdw_read_state "$WS" migrate_status)" = "pending" ]
  [ "$(rdw_read_state "$WS" check_status)" = "pending" ]
  [ -f "$dump" ]
}

# ---- F1510: 復元 ----

# RDC-REQ-F1510: upgrade-db で作った dump から、旧タグ・旧マウント先へ復元できる
@test "[RDC-REQ-F1510] upgrade-db --restore: dump のファイル名から旧タグを判別し、イメージ行・マウント先・記録を書き戻す" {
  _ready_done 17-alpine
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  local dump
  dump=$(_upgrade_dump)
  run rdw upgrade-db --force --restore "$dump" < /dev/null
  [ "$status" -eq 0 ]
  _compose_image | grep -qx '    image: postgres:17-alpine'
  _compose_mount | grep -qx '      - db_data:/var/lib/postgresql/data'
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:17-alpine" ]
  [ "$(rdw_read_state "$WS" import_status)" = "done" ]
  [ "$(rdw_read_state "$WS" migrate_status)" = "pending" ]
  [ "$(rdw_read_state "$WS" check_status)" = "pending" ]
  [ -f "$dump" ]
}

# RDC-REQ-F1510: タグに _・.・- を含むファイル名から、末尾の日時を除いたタグを取り出す
@test "[RDC-REQ-F1510] upgrade-db --restore: タグに _ . - を含むファイル名から復元先を判別する" {
  _ready_done 18-alpine
  local f="$WS/dbdump/upgrade_db_from_17_beta-1.2_20260101-000000.dump"
  touch "$f"
  cd "$WS"
  run rdw upgrade-db --force --restore "$f" < /dev/null
  [ "$status" -eq 0 ]
  _compose_image | grep -qx '    image: postgres:17_beta-1.2'
  _compose_mount | grep -qx '      - db_data:/var/lib/postgresql/data'
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:17_beta-1.2" ]
}

# RDC-REQ-F1510: ファイル名から復元先を判別できない場合は、何も変更せず失敗終了する
@test "[RDC-REQ-F1510] upgrade-db --restore: ファイル名から復元先を判別できない場合は失敗終了し、何も変更しない" {
  _ready_done 17-alpine
  cd "$WS"
  local before name
  for name in "dbdump_redmine_6.1.2_20260101-000000.dump" "upgrade_db_from_17-alpine.dump" \
              "upgrade_db_from_latest_20260101-000000.dump" "upgrade_db_from__20260101-000000.dump" \
              "upgrade_db_from_a:b_20260101-000000.dump"; do
    touch "$WS/dbdump/$name"
    before=$(_snapshot)
    run rdw upgrade-db --force --restore "$WS/dbdump/$name" < /dev/null
    [ "$status" -ne 0 ] || { echo "accepted: $name"; false; }
    echo "$output" | grep -q "復元先" || { echo "no message for: $name"; echo "$output"; false; }
    [ "$(_snapshot)" = "$before" ] || { echo "changed by: $name"; false; }
    rm -f "$WS/dbdump/$name"
  done
}

# RDC-REQ-F1510: DUMP_PATH が存在しない・通常ファイルでない場合は失敗終了する
@test "[RDC-REQ-F1510] upgrade-db --restore: DUMP_PATH が存在しない・通常ファイルでない場合は失敗終了し、何も変更しない" {
  _ready_done 17-alpine
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --force --restore "$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump" < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -qF "upgrade_db_from_16-alpine_20260101-000000.dump"
  [ "$(_snapshot)" = "$before" ]
  mkdir "$WS/dbdump/upgrade_db_from_16-alpine_20260101-000001.dump"
  before=$(_snapshot)
  run rdw upgrade-db --force --restore "$WS/dbdump/upgrade_db_from_16-alpine_20260101-000001.dump" < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -qF "upgrade_db_from_16-alpine_20260101-000001.dump"
  [ "$(_snapshot)" = "$before" ]
}

# RDC-REQ-F1510: DUMP_PATH の指定なし（自動探索・自動採用をしない）は失敗終了する
@test "[RDC-REQ-F1510] upgrade-db --restore: DUMP_PATH を指定しない場合は失敗終了し、dbdump/ の dump を自動採用しない" {
  _ready_done 17-alpine
  touch "$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump"
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --force --restore < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q -- "--restore"
  [ "$(_snapshot)" = "$before" ]
}

# RDC-REQ-F1510: 現在の記録済みタグと復元先タグが同一でも、変更不要として終了せず復元を実行する
@test "[RDC-REQ-F1510] upgrade-db --restore: 記録済みタグと復元先タグが同一でも復元を実行する" {
  _ready_done 17-alpine
  touch "$WS/dbdump/upgrade_db_from_17-alpine_20260101-000000.dump"
  cd "$WS"
  _set_state migrate_status done
  run rdw upgrade-db --force --restore "$WS/dbdump/upgrade_db_from_17-alpine_20260101-000000.dump" < /dev/null
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "変更不要"
  [ "$(rdw_read_state "$WS" migrate_status)" = "pending" ]
}

# RDC-REQ-F1510: 復元に失敗しても DUMP_PATH は削除されず、同じ --restore での再実行が案内される
@test "[RDC-REQ-F1510] upgrade-db --restore: リストアに失敗しても dump は削除されず、再実行が案内される" {
  _ready_done 17-alpine
  local f="$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump"
  touch "$f"
  cd "$WS"
  RDC_MOCK_UPGRADE_DB_FAIL_STEP=restore run rdw upgrade-db --force --restore "$f" < /dev/null
  [ "$status" -ne 0 ]
  [ -f "$f" ]
  echo "$output" | grep -q -- "upgrade-db --restore"
}

# RDC-REQ-F1510: 自動探索しない（dbdump/ の dump は --restore を明示しない限り使われない）
@test "[RDC-REQ-F1510] upgrade-db: --restore を指定しない移行では、既存の dump を復元に使わない" {
  _ready_done 17-alpine
  touch "$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump"
  cd "$WS"
  run rdw upgrade-db --force --postgres-tag 18-alpine < /dev/null
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:18-alpine" ]
}

# ---- F1511: 排他 ----

# RDC-REQ-F1511: --restore と --postgres-tag の同時指定は失敗終了し、何も変更しない
@test "[RDC-REQ-F1511] upgrade-db: --restore と --postgres-tag の同時指定は失敗終了し、何も変更しない" {
  _ready_done 17-alpine
  local f="$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump"
  touch "$f"
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --force --restore "$f" --postgres-tag 18-alpine < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "同時"
  [ "$(_snapshot)" = "$before" ]
}

# RDC-REQ-F1511: どちらも指定しない場合・未知のオプションは失敗終了する
@test "[RDC-REQ-F1511] upgrade-db: どちらも指定しない場合と未知のオプションは失敗終了する" {
  _ready_done 17-alpine
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --force < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q -- "--postgres-tag"
  run rdw upgrade-db --force --no-such-option < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q -- "--no-such-option"
  [ "$(_snapshot)" = "$before" ]
}

# ---- F1512: --restore の事前確認 ----

# RDC-REQ-F1512: import_status が done でなくても --restore を実行できる
@test "[RDC-REQ-F1512] upgrade-db --restore: import_status が done でなくても --force で実行できる" {
  _ready_not_imported 17-alpine
  local f="$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump"
  touch "$f"
  cd "$WS"
  run rdw upgrade-db --force --restore "$f" < /dev/null
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" postgres_image_tag)" = "postgres:16-alpine" ]
  [ "$(rdw_read_state "$WS" import_status)" = "done" ]
}

# RDC-REQ-F1512: --restore は非対話かつ --force なしでは確認なしに失敗終了する
@test "[RDC-REQ-F1512] upgrade-db --restore: 非対話かつ --force なしは失敗終了し、--force を案内して何も変更しない" {
  _ready_not_imported 17-alpine
  local f="$WS/dbdump/upgrade_db_from_16-alpine_20260101-000000.dump"
  touch "$f"
  cd "$WS"
  local before
  before=$(_snapshot)
  run rdw upgrade-db --restore "$f" < /dev/null
  [ "$status" -ne 0 ]
  echo "$output" | grep -q -- "--force"
  [ "$(_snapshot)" = "$before" ]
}
