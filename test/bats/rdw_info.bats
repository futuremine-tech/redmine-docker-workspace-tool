#!/usr/bin/env bats
# test/bats/rdw_info.bats
# 結合テスト: info サブコマンド（InfoService#run、機械可読ワークスペース情報出力）
# 根拠要件: RDC-REQ-F1401〜F1409, RDC-REQ-F1410〜F1411, RDC-REQ-F0972〜F0979

source test/helpers/rdw_helpers.sh

setup() {
  WS=$(rdw_make_workspace)
}

teardown() {
  rm -rf "$WS"
}

# rdw_info_write_compose_with_image()
# awk抽出対象となる redmine サービスの image: 行を含む docker-compose.yml を配置する
rdw_info_write_compose_with_image() {
  local ws="${1:?workspace_path required}"
  local image="${2:?image required}"
  cat > "$ws/docker-compose.yml" <<EOF
services:
  redmine:
    image: ${image}
  db:
    image: postgres:16
EOF
}

# rdw_info_write_manifest()
# verification/manifest.json を配置する（manifest_builder_build_success と同形式）
rdw_info_write_manifest() {
  local ws="${1:?workspace_path required}"
  local digest="${2:?digest required}"
  local timestamp="${3:?timestamp required}"
  cat > "$ws/verification/manifest.json" <<EOF
{
  "status": "passed",
  "target": "redmine:6.1.2",
  "base_image_digest": "${digest}",
  "migrate": "done",
  "check": "done",
  "plugins": [],
  "timestamp": "${timestamp}"
}
EOF
}

# ---- InfoService#run: 基本出力（人間可読） ----

# RDC-REQ-F1401: info はワークスペースを自動解決し既定で人間可読形式で表示する
@test "[RDC-REQ-F1401] info run: 既定では人間可読形式でワークスペース情報を表示する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Workspace Info"
}

# RDC-REQ-F0972: info は対象製品種別・base_image_tag・bind・relative_url_root・各ステップ完了状況を出力する
@test "[RDC-REQ-F0972] info run: 対象製品種別・base_image_tag・bind・各ステップ完了状況を出力する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "base_image_tag=redmine:6.1.2" \
    "redmine_bind=127.0.0.1:38080" "relative_url_root=/redmine" \
    "init_status=done" "generate_status=done" "import_status=done" \
    "migrate_status=done" "check_status=pending"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "base_image: redmine:6.1.2"
  echo "$output" | grep -q "127.0.0.1:38080"
  echo "$output" | grep -q "init"
  echo "$output" | grep -q "done"
  echo "$output" | grep -q "prepare-db"
  echo "$output" | grep -q "check"
  echo "$output" | grep -q "pending"
}

# RDC-REQ-F1402A: info はワークスペースの絶対パスを出力する
@test "[RDC-REQ-F1402A] info run: ワークスペースのディレクトリパス（絶対パス）を出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "$WS"
}

# RDC-REQ-F0972: info は docker-compose.yml から使用イメージ名を出力する
@test "[RDC-REQ-F0972] info run: generate 完了後は使用イメージ名を出力する" {
  rdw_full_state_passenger "$WS"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "futuremine/redmine:6.1.2"
}

# RDC-REQ-F1402: info は generate 未完了で docker-compose.yml が存在しない場合、使用イメージ名を未生成と表現する
@test "[RDC-REQ-F1402] info run: generate 未完了時は使用イメージ名を未生成として表現する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" \
    "generate_status=pending" "import_status=pending" \
    "migrate_status=pending" "check_status=pending"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "not generated"
}

# RDC-REQ-F1445, F1448: target_image_tagが空（explicitモード）でも、generateが検出結果でproductを
# 埋めていればproduct:行が単独形式（コロン無し）で表示され、base_image:行に実際のイメージ参照が出る
@test "[RDC-REQ-F1445][RDC-REQ-F1448] info run: explicitモードでproduct行が単独形式・base_image行に実際の参照が表示される" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "image_source=explicit" \
    "image_ref=futuremine/redmica:4.1.3" "product=redmica" "target_image_tag=" \
    "base_image_tag=futuremine/redmica:4.1.3" \
    "redmine_version=4.1.3" \
    "init_status=done" "generate_status=done" "import_status=done" \
    "migrate_status=done" "check_status=pending"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "^product:    redmica$"
  ! echo "$output" | grep -q "product:.*redmica:"
  echo "$output" | grep -q "^base_image: futuremine/redmica:4.1.3$"
}

# RDC-REQ-F1445: presetモード（target_image_tagが非空）でもproduct:行は常に単独形式で表示する
@test "[RDC-REQ-F1445] info run: presetモードでもproduct:行は常に単独形式で表示する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "^product:    redmine$"
  ! echo "$output" | grep -q "product:.*redmine:"
  echo "$output" | grep -q "^base_image: redmine:6.1.2$"
}

# ---- InfoService#run: JSON出力 ----

# RDC-REQ-F0973: info --json の出力が有効なJSON形式である
@test "[RDC-REQ-F0973] info --json: 出力が有効なJSON形式である" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; json.load(sys.stdin)"
}

# RDC-REQ-F1410: info --json は主要フィールドを含むJSONを標準出力へ出力する
@test "[RDC-REQ-F1410] info --json: 対象製品種別・base_image_tag・使用イメージ名・bind・relative_url_root・パス・ステップ・稼働状態を含む" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "base_image_tag=redmine:6.1.2" \
    "redmine_bind=127.0.0.1:38080" "relative_url_root=/redmine" \
    "init_status=done" "generate_status=done" "import_status=done" \
    "migrate_status=done" "check_status=pending"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"workspace_path":'
  echo "$output" | grep -q '"mode": "passenger"'
  echo "$output" | grep -q '"product": "redmine"'
  echo "$output" | grep -q '"base_image_tag": "redmine:6.1.2"'
  echo "$output" | grep -q '"image": "futuremine/redmine:6.1.2"'
  echo "$output" | grep -q '"redmine_bind": "127.0.0.1:38080"'
  echo "$output" | grep -q '"relative_url_root": "/redmine"'
  echo "$output" | grep -q '"steps":'
  echo "$output" | grep -q '"prepare-db": "done"'
  echo "$output" | grep -q '"runtime":'
}

# RDC-REQ-F1448: info --json は、generateが検出結果で埋めたproductをそのまま出力する
# （explicit時にproductが空のままにならない）
@test "[RDC-REQ-F1448] info --json: generateが検出結果で埋めたproductをそのまま出力する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "image_source=explicit" \
    "image_ref=futuremine/redmica:4.1.3" "product=redmica" "target_image_tag=" \
    "base_image_tag=futuremine/redmica:4.1.3" \
    "redmine_version=4.1.3" \
    "init_status=done" "generate_status=done" "import_status=done" \
    "migrate_status=done" "check_status=pending"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['product'] == 'redmica'; assert d['base_image_tag'] == 'futuremine/redmica:4.1.3'"
}

# RDC-REQ-F1455: info の人間可読・--json出力にtarget_image_tagが含まれずbase_image_tagが含まれる
@test "[RDC-REQ-F1455] info: 人間可読・--json出力にtarget_image_tagが含まれずbase_image_tagが含まれる" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -qi "target_image_tag"

  run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'target_image_tag' not in d; assert d['base_image_tag'] == 'redmine:6.1.2'"
}

# RDC-REQ-F1403是正: info --json の verification オブジェクトは base_image_digest というキーで出力する（image_digest ではない）
@test "[RDC-REQ-F1403] info --json: verification オブジェクトは base_image_digest というキーで出力する" {
  rdw_full_state_passenger "$WS"
  rdw_info_write_manifest "$WS" "sha256:abcd1234" "2026-08-17T02:00:00Z"
  cd "$WS"
  run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['verification']['base_image_digest'] == 'sha256:abcd1234'; assert 'image_digest' not in d['verification']"
}

# ---- InfoService#run: 実バージョン出力 (RDC-REQ-F1413, F1414, F1415) ----

# RDC-REQ-F1414: redmine_version が .rdc_state にある場合は target_image_tag ではなくその値を出力する
@test "[RDC-REQ-F1414] info run: redmine_version が保存されている場合はタグではなく実バージョンを出力する（人間可読）" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "product=redmine" \
    "target_image_tag=latest" "redmine_version=7.0.4" "init_status=done" \
    "generate_status=done" "import_status=done" "migrate_status=done" \
    "check_status=pending"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "version:.*7.0.4"
}

# RDC-REQ-F1414: info --json も同様に redmine_version を優先して出力する
@test "[RDC-REQ-F1414] info --json: redmine_version が保存されている場合はタグではなく実バージョンを出力する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "product=redmine" \
    "target_image_tag=latest" "redmine_version=7.0.4" "init_status=done" \
    "generate_status=done" "import_status=done" "migrate_status=done" \
    "check_status=pending"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['redmine_version'] == '7.0.4'"
}

# RDC-REQ-F1414: redmine_version が未保存（本機能実装前に generate 済み・Passenger等）の場合は target_image_tag へフォールバックする
@test "[RDC-REQ-F1414] info run: redmine_version が未保存の場合は target_image_tag へフォールバックする" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "version:.*6.1.2"
}

# RDC-REQ-F1414: redmine_version=unknown（検出失敗）の場合も target_image_tag へフォールバックする
@test "[RDC-REQ-F1414] info run: redmine_version=unknown の場合も target_image_tag へフォールバックする" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "product=redmine" \
    "target_image_tag=7.0.0" "redmine_version=unknown" "init_status=done" \
    "generate_status=done" "import_status=done" "migrate_status=done" \
    "check_status=pending"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "version:.*7.0.0"
}

# RDC-REQ-F1415: redmine_version の出力は Docker デーモン疎通不可時でも .rdc_state の値をそのまま出力する（Docker非依存）
@test "[RDC-REQ-F1415] info run: Docker 疎通不可時でも redmine_version は .rdc_state の値をそのまま出力する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "product=redmine" \
    "target_image_tag=latest" "redmine_version=7.0.4" "init_status=done" \
    "generate_status=done" "import_status=done" "migrate_status=done" \
    "check_status=pending"
  cd "$WS"
  RDC_MOCK_DOCKER_DAEMON_REACHABLE=false run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "version:.*7.0.4"
}

# ---- InfoService#run: Rubyバージョン出力 (RDC-REQ-F1458) ----

# RDC-REQ-F1458: ruby_version が .rdc_state にある場合は info（人間可読）に出力する
@test "[RDC-REQ-F1458] info run: ruby_version が保存されている場合はその値を出力する" {
  rdw_full_state_passenger "$WS"
  echo "ruby_version=4.0.10" >> "$WS/.rdc_state"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "^ruby:.*4.0.10$"
}

# RDC-REQ-F1458: info --json も同様に ruby_version を出力する
@test "[RDC-REQ-F1458] info --json: ruby_version を出力する" {
  rdw_full_state_passenger "$WS"
  echo "ruby_version=4.0.10" >> "$WS/.rdc_state"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['ruby_version'] == '4.0.10'"
}

# RDC-REQ-F1458: ruby_version が未保存（取得不能）の場合は unknown を出力し、他の出力項目を妨げない
@test "[RDC-REQ-F1458] info run: ruby_version が未保存の場合は unknown を出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "^ruby:.*unknown$"
  echo "$output" | grep -q "Workspace Info"
}

# ---- InfoService#run: プラグイン一覧 (RDC-REQ-F1459) ----

# RDC-REQ-F1459: 追跡情報のあるプラグインは名前・取得元URL・refを info に表示する
@test "[RDC-REQ-F1459] info run: 追跡情報のあるプラグインは名前・取得元URL・refを表示する" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/tracked_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/tracked_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/tracked_plugin"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Plugins:"
  echo "$output" | grep -q "tracked_plugin"
  echo "$output" | grep -q "https://example.com/tracked_plugin.git"
  echo "$output" | grep -q "v1.0.0"
}

# RDC-REQ-F1459: 追跡情報のないプラグインは [manual] として表示する
@test "[RDC-REQ-F1459] info run: 追跡情報のないプラグインは [manual] として表示する" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/manual_plugin"
  touch "$WS/plugins/manual_plugin/init.rb"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "manual_plugin"
  echo "$output" | grep -qi "\[manual\]"
}

# RDC-REQ-F1459: プラグイン未導入の場合はその旨を表示する
@test "[RDC-REQ-F1459] info run: プラグイン未導入の場合は未導入である旨を表示する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "no plugins installed"
}

# RDC-REQ-F1459: info --json はプラグイン一覧を配列で出力し、追跡情報なしは null にする
@test "[RDC-REQ-F1459] info --json: プラグイン一覧を name/source/ref で出力する" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/tracked_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/tracked_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/tracked_plugin"
  mkdir -p "$WS/plugins/manual_plugin"
  touch "$WS/plugins/manual_plugin/init.rb"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
plugins = {p['name']: p for p in d['plugins']}
assert plugins['tracked_plugin']['source'] == 'https://example.com/tracked_plugin.git'
assert plugins['tracked_plugin']['ref'] == 'v1.0.0'
assert plugins['manual_plugin']['source'] is None
assert plugins['manual_plugin']['ref'] is None
"
}

# RDC-REQ-F1459: プラグイン未導入時、info --json の plugins は空配列になる
@test "[RDC-REQ-F1459] info --json: プラグイン未導入時は空配列を出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert d['plugins'] == []"
}

# RDC-REQ-F1459是正（回帰確認）: status の既存プラグイン一覧表示はinfo拡張後も変化しない
@test "[RDC-REQ-F1459] status: プラグイン一覧の既存表示はinfo拡張後も変化しない（回帰確認）" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/tracked_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/tracked_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/tracked_plugin"
  mkdir -p "$WS/plugins/manual_plugin"
  touch "$WS/plugins/manual_plugin/init.rb"
  cd "$WS"
  run rdw status
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "tracked_plugin"
  echo "$output" | grep -q "https://example.com/tracked_plugin.git"
  echo "$output" | grep -q "manual_plugin"
  echo "$output" | grep -qi "\[manual\]"
}

# ---- InfoService#run: DBコンテナ稼働状態 (RDC-REQ-F1460) ----

# RDC-REQ-F1460: dbコンテナ稼働中の場合、db_state/db_started_atを出力する（redmineの状態とは独立）
@test "[RDC-REQ-F1460] info run: dbコンテナ稼働中の場合は db_state と起動日時を出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false RDC_MOCK_DB_CONTAINER_STARTED_AT="2026-08-17T02:05:09Z" run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "stopped"
  echo "$output" | grep -q "db_state:.*running"
  echo "$output" | grep -q "2026-08-17T02:05:09Z"
}

# RDC-REQ-F1460: dbコンテナ停止中の場合は db_state: stopped を出力する
@test "[RDC-REQ-F1460] info run: dbコンテナ停止中の場合は db_state: stopped を出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_DB_RUNNING=false run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "db_state:.*stopped"
}

# RDC-REQ-F1460: Docker疎通不可時はdb_stateもunknownとなり、他の出力項目には影響しない
@test "[RDC-REQ-F1460] info run: Docker疎通不可時は db_state も unknown になる" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_DOCKER_DAEMON_REACHABLE=false run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "db_state:.*unknown"
  echo "$output" | grep -q "Workspace Info"
}

# RDC-REQ-F1460: info --json は runtime.db にネストしてstate/started_atを出力する
@test "[RDC-REQ-F1460] info --json: runtime.db に db の稼働状態を出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false RDC_MOCK_DB_CONTAINER_STARTED_AT="2026-08-17T02:05:09Z" run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
assert d['runtime']['db']['state'] == 'running'
assert d['runtime']['db']['started_at'] == '2026-08-17T02:05:09Z'
"
}

# ---- InfoService#run: DB接続情報 (RDC-REQ-F1461) ----

# RDC-REQ-F1461: generate完了後、DB接続情報（ホスト・内部ポート）を出力する
@test "[RDC-REQ-F1461] info run: generate完了後はDB接続情報を出力する" {
  rdw_full_state_passenger "$WS"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Database:"
  echo "$output" | grep -q "host:.*db"
  echo "$output" | grep -q "port:.*5432"
}

# RDC-REQ-F1461: データベース名・ユーザー名は認証試行の手がかりとなるため出力しない
@test "[RDC-REQ-F1461] info run: データベース名・ユーザー名は出力に含まれない" {
  rdw_full_state_passenger "$WS"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Database:"
  ! echo "$output" | grep -qi "^\s*name:"
  ! echo "$output" | grep -qi "^\s*user:"
}

# RDC-REQ-F1461: postgres_publish_portが設定されている場合は公開ポートも表示する
@test "[RDC-REQ-F1461] info run: postgres_publish_port設定時は公開ポートを表示する" {
  rdw_full_state_passenger "$WS"
  echo "postgres_publish_port=55432" >> "$WS/.rdc_state"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "published_port:.*55432"
}

# RDC-REQ-F1461: postgres_publish_port未設定時は公開ポート行を省略する
@test "[RDC-REQ-F1461] info run: postgres_publish_port未設定時は公開ポート行を省略する" {
  rdw_full_state_passenger "$WS"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "published_port:"
}

# RDC-REQ-F1461: generate未完了（docker-compose.yml不在）の場合はDatabaseセクション自体を省略する
@test "[RDC-REQ-F1461] info run: generate未完了時はDatabaseセクション自体を省略する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" \
    "generate_status=pending" "import_status=pending" \
    "migrate_status=pending" "check_status=pending"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "Database:"
}

# RDC-REQ-F1461: info --json はDB接続情報をdb_connectionオブジェクトで出力する
@test "[RDC-REQ-F1461] info --json: db_connectionオブジェクトを出力する" {
  rdw_full_state_passenger "$WS"
  echo "postgres_publish_port=55432" >> "$WS/.rdc_state"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
c = d['db_connection']
assert c['host'] == 'db'
assert c['port'] == 5432
assert c['published_port'] == 55432
assert 'database' not in c
assert 'username' not in c
"
}

# RDC-REQ-F1461: generate未完了時、info --json にdb_connectionキー自体が存在しない
@test "[RDC-REQ-F1461] info --json: generate未完了時はdb_connectionキーが存在しない" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" \
    "generate_status=pending" "import_status=pending" \
    "migrate_status=pending" "check_status=pending"
  cd "$WS"
  run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'db_connection' not in d"
}

# RDC-REQ-F1461: Database セクション表示時も、パスワード等の認証情報は一切含まれない（RDC-REQ-F1407準拠）
@test "[RDC-REQ-F1461] info run: Database セクション表示時もDB接続パスワード等の機密情報が含まれない" {
  rdw_full_state_passenger "$WS"
  echo "db_password=super-secret-password" >> "$WS/.rdc_state"
  echo "secret_key_base=super-secret-key-base" >> "$WS/.rdc_state"
  rdw_info_write_compose_with_image "$WS" "futuremine/redmine:6.1.2"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Database:"
  ! echo "$output" | grep -qi "super-secret-password"
  ! echo "$output" | grep -qi "super-secret-key-base"
}

# ---- InfoService#run: verification 要約 (RDC-REQ-F1403) ----

# RDC-REQ-F0974: check 完了時は verification manifest の要約（検証日時・image digest）を出力する
@test "[RDC-REQ-F0974] info run: check 完了時は検証日時と image digest を出力する" {
  rdw_full_state_passenger "$WS"
  rdw_info_write_manifest "$WS" "sha256:abcd1234" "2026-08-17T02:00:00Z"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "sha256:abcd1234"
  echo "$output" | grep -q "2026-08-17T02:00:00Z"
}

# RDC-REQ-F1403是正: check 完了時の人間可読出力は base_image_digest というラベルで表示する（image_digest ではない）
@test "[RDC-REQ-F1403] info run: verification 要約は base_image_digest というラベルで表示する" {
  rdw_full_state_passenger "$WS"
  rdw_info_write_manifest "$WS" "sha256:abcd1234" "2026-08-17T02:00:00Z"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "base_image_digest:"
  ! echo "$output" | grep -qE "^\s*image_digest:"
}

# RDC-REQ-F0974: check 未完了時はその旨を表現する
@test "[RDC-REQ-F0974] info run: check 未完了時は未完了である旨を表現する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" \
    "generate_status=done" "import_status=done" \
    "migrate_status=done" "check_status=pending"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "check not completed\|未完了"
}

# ---- InfoService#run: コンテナ稼働状態 (RDC-REQ-F1404) ----

# RDC-REQ-F0975: コンテナ実行中の場合、稼働状態「実行中」と起動日時を出力する
@test "[RDC-REQ-F0975] info run: コンテナ実行中の場合は稼働状態と起動日時を出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_CONTAINER_STARTED_AT="2026-08-17T02:05:11Z" run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "running\|実行中"
  echo "$output" | grep -q "2026-08-17T02:05:11Z"
}

# RDC-REQ-F1404: コンテナ停止中の場合は稼働状態「停止中」を出力する
@test "[RDC-REQ-F1404] info run: コンテナ停止中の場合は稼働状態を停止中として出力する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "stopped\|停止中"
}

# RDC-REQ-F0976: Docker デーモン疎通不可のとき、稼働状態を「不明」として出力し他の情報は通常通り出力したうえで正常終了する
@test "[RDC-REQ-F0976] info run: Docker 疎通不可時は稼働状態を不明として出力し正常終了する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_DOCKER_DAEMON_REACHABLE=false run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "unknown\|不明"
  echo "$output" | grep -q "Workspace Info"
  echo "$output" | grep -q "redmine:6.1.2"
}

# RDC-REQ-F0001: info は Docker 操作必須サブコマンド群の対象外であり、疎通不可でも即エラー終了しない
@test "[RDC-REQ-F0001] info run: Docker 疎通不可でも他の即エラー終了群とは異なり正常終了する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  RDC_MOCK_DOCKER_DAEMON_REACHABLE=false run rdw info
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "接続できません"
}

# ---- InfoService#run: 未初期化・破損時のエラー (RDC-REQ-F1405, F1411) ----

# RDC-REQ-F0977: .rdc_state が存在しない場合は失敗終了し init を案内する
@test "[RDC-REQ-F0977] info run: .rdc_state が存在しない場合は失敗終了し init を案内する" {
  cd "$WS"
  run rdw info
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "not initialized\|初期化されていません"
  echo "$output" | grep -qv "Unknown subcommand"
}

# RDC-REQ-F0977: クリーン済みワークスペースでは失敗終了する
@test "[RDC-REQ-F0977] info run: クリーン済みワークスペースでは失敗終了する" {
  rdw_init_state "$WS" "clean_status=done"
  cd "$WS"
  run rdw info
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "not initialized\|初期化されていません"
  echo "$output" | grep -qv "Unknown subcommand"
}

# RDC-REQ-F1411: 未初期化ワークスペースで info --json を実行した場合、エラー内容を含むJSONが出力され非ゼロ終了する
@test "[RDC-REQ-F1411] info --json: 未初期化ワークスペースではエラーJSONを出力し非ゼロ終了する" {
  cd "$WS"
  run rdw info --json
  [ "$status" -ne 0 ]
  echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'error' in d"
}

# ---- InfoService#run: 読み取り専用・機密情報除外 (RDC-REQ-F0978, F0979) ----

# RDC-REQ-F0978: info 実行後も .rdc_state およびワークスペース配下の生成物を変更しない
@test "[RDC-REQ-F0978] info run: 実行後も .rdc_state が変更されない（読み取り専用）" {
  rdw_full_state_passenger "$WS"
  before=$(cat "$WS/.rdc_state")
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  after=$(cat "$WS/.rdc_state")
  [ "$before" = "$after" ]
}

# RDC-REQ-F0979: info の出力にDB接続パスワードやsecret key等の機密情報が含まれない
@test "[RDC-REQ-F0979] info run: 出力にDB接続パスワードやsecret key等の機密情報が含まれない" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" "generate_status=pending" \
    "import_status=pending" "migrate_status=pending" "check_status=pending" \
    "db_password=super-secret-password" "secret_key_base=super-secret-key-base"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -qi "super-secret-password"
  ! echo "$output" | grep -qi "super-secret-key-base"
}

# ---- InfoService: Usage (RDC-REQ-F1408, F1409) ----

# RDC-REQ-F1408, F1409: info --help は役割・--jsonオプション・出力情報カテゴリの概要を表示する
@test "[RDC-REQ-F1408][RDC-REQ-F1409] info --help: Usage を表示する" {
  cd "$WS"
  run rdw info --help
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Usage:"
  echo "$output" | grep -q -- "--json"
}

# ---- プラグインの版情報 (RDC-REQ-F1480 / RDC-REQ-F1481) ----

# RDC-REQ-F1481: info の人間可読出力でも status と同じ書式で版情報を併記する
@test "[RDC-REQ-F1481] info run: 版情報があるプラグインは版情報を併記する" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/versioned_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/versioned_plugin.git\nref=main\nversion=v1.2.0\n' \
    > "$WS/.rdc_plugins/versioned_plugin"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "versioned_plugin .*(ref: main) \[version: v1.2.0\]"
}

# RDC-REQ-F1481: info --json の plugins[] に version が含まれる（記録なし・manual は null）
@test "[RDC-REQ-F1481] info --json: プラグインの version を文字列で出力し、無い場合は null にする" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/versioned_plugin" "$WS/plugins/old_plugin" "$WS/plugins/manual_plugin" \
    "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/versioned_plugin.git\nref=main\nversion=v1.2.0\n' \
    > "$WS/.rdc_plugins/versioned_plugin"
  printf 'git_url=https://example.com/old_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/old_plugin"
  touch "$WS/plugins/manual_plugin/init.rb"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
p = {x['name']: x for x in d['plugins']}
assert p['versioned_plugin']['version'] == 'v1.2.0'
assert p['old_plugin']['version'] is None
assert p['manual_plugin']['version'] is None
"
}

# RDC-REQ-F1481: 既存フィールド（name・source・ref）の意味と形式は変わらない
@test "[RDC-REQ-F1481] info --json: 版情報の追加後も name・source・ref の値は変わらない" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/versioned_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/versioned_plugin.git\nref=main\nversion=v1.2.0\n' \
    > "$WS/.rdc_plugins/versioned_plugin"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
p = d['plugins'][0]
assert p['name'] == 'versioned_plugin'
assert p['source'] == 'https://example.com/versioned_plugin.git'
assert p['ref'] == 'main'
"
}

# RDC-REQ-F1481: ref が空で版情報がある場合に、項目がずれない（人間可読・JSON）
@test "[RDC-REQ-F1481] info: ref が空で版情報がある場合も項目がずれない" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/noref_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/noref_plugin.git\nref=\nversion=1a2b3c4\n' \
    > "$WS/.rdc_plugins/noref_plugin"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "noref_plugin .*https://example.com/noref_plugin.git \[version: 1a2b3c4\]"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
p = json.load(sys.stdin)['plugins'][0]
assert p['ref'] is None
assert p['version'] == '1a2b3c4'
"
}

# RDC-REQ-F1481: 版情報に " や \ を含んでも info --json は有効な JSON になる
@test "[RDC-REQ-F1481] info --json: 版情報に引用符・バックスラッシュを含んでも有効なJSONで出力する" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/quote_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/quote_plugin.git\nref=main\nversion=v1"x\\y\n' \
    > "$WS/.rdc_plugins/quote_plugin"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
p = json.load(sys.stdin)['plugins'][0]
assert p['version'] == 'v1\"x\\\\y', repr(p['version'])
"
}

# RDC-REQ-F1480: 版情報が無いサイドカーのみの環境で、info の人間可読出力は変更前と同一
@test "[RDC-REQ-F1480] info run: 版情報が記録されていないプラグインの表示は現行と同一である（回帰確認）" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/old_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/old_plugin.git\nref=v1.0.0\n' \
    > "$WS/.rdc_plugins/old_plugin"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "^  old_plugin  *https://example.com/old_plugin.git (ref: v1.0.0)$"
  ! echo "$output" | grep -q "\[version:"
}

# ---- JSONエスケープ (RDC-REQ-F1401 / RDC-REQ-F0973) ----

# RDC-REQ-F1401: プラグインの source・ref・name に " や \ を含んでも有効なJSONで、値が元に復元される
@test "[RDC-REQ-F1401] info --json: プラグインの source・ref・name に引用符・バックスラッシュを含んでも有効なJSONで出力する" {
  rdw_full_state_passenger "$WS"
  mkdir -p "$WS/plugins/we\"ird_plugin" "$WS/.rdc_plugins"
  printf 'git_url=https://example.com/a"b.git\nref=v1"x\\y\n' \
    > "$WS/.rdc_plugins/we\"ird_plugin"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
p = json.load(sys.stdin)['plugins'][0]
assert p['name'] == 'we\"ird_plugin', repr(p['name'])
assert p['source'] == 'https://example.com/a\"b.git', repr(p['source'])
assert p['ref'] == 'v1\"x\\\\y', repr(p['ref'])
"
}

# RDC-REQ-F1401: .rdc_state の値に " を含んでも info --json が有効なJSONになる
@test "[RDC-REQ-F1401] info --json: .rdc_state の値に引用符を含んでも有効なJSONで出力する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    'base_image_tag=6.1"x' "init_status=done" \
    "generate_status=done" "import_status=done" "migrate_status=done" "check_status=done"
  cd "$WS"
  RDC_MOCK_REDMINE_RUNNING=false run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
assert d['base_image_tag'] == '6.1\"x', repr(d['base_image_tag'])
"
}

# ---- PostgreSQLイメージタグの出力 (RDC-REQ-F1513) ----

# RDC-REQ-F1513: 人間可読形式に .rdc_state の postgres_image_tag を表示する
@test "[RDC-REQ-F1513] info run: PostgreSQLイメージタグを表示する" {
  rdw_full_state_passenger "$WS"
  echo "postgres_image_tag=postgres:17-alpine" >> "$WS/.rdc_state"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE '^postgres:[[:space:]]+postgres:17-alpine$'
}

# RDC-REQ-F1513: --json に postgres_image_tag を含め、値が JSON 文字列として正しい
@test "[RDC-REQ-F1513] info --json: postgres_image_tag を出力する" {
  rdw_full_state_passenger "$WS"
  echo "postgres_image_tag=postgres:18-alpine" >> "$WS/.rdc_state"
  cd "$WS"
  run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
assert d['postgres_image_tag'] == 'postgres:18-alpine', repr(d.get('postgres_image_tag'))
"
}

# RDC-REQ-F1513: 記録が無い場合は unknown と表示し、他の出力項目には影響しない
@test "[RDC-REQ-F1513] info: postgres_image_tag の記録が無い場合は人間可読・JSONとも unknown と表示する" {
  rdw_full_state_passenger "$WS"
  cd "$WS"
  run rdw info
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE '^postgres:[[:space:]]+unknown$'
  echo "$output" | grep -q "ruby:"
  run rdw info --json
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
d = json.load(sys.stdin)
assert d['postgres_image_tag'] == 'unknown', repr(d.get('postgres_image_tag'))
assert 'ruby_version' in d
"
}

# RDC-REQ-F1513: status の出力には PostgreSQL イメージタグを追加しない（回帰確認）
@test "[RDC-REQ-F1513] status: PostgreSQLイメージタグは出力しない" {
  rdw_full_state_passenger "$WS"
  echo "postgres_image_tag=postgres:17-alpine" >> "$WS/.rdc_state"
  cd "$WS"
  run rdw status
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "postgres:17-alpine"
  run rdw status --json
  ! echo "$output" | grep -q "postgres_image_tag"
}
