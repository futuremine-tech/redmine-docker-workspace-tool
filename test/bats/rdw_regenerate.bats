#!/usr/bin/env bats
# test/bats/rdw_regenerate.bats
# 結合テスト: regenerate サブコマンド
# 根拠要件: RDC-REQ-F1488〜RDC-REQ-F1495
# 設計: develop/docs/1N-DESIGN-F1488-regenerate-and-status-json-plugins.md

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
  rm -rf "$WS" "$OUTSIDE"
}

# generate を実行して再生成の前提状態（generate_status=done）を作る
_generate() {
  ( cd "$WS" && rdw generate "$@" > /dev/null )
}

# 下流ステップを完了状態にし、generate_completed_at を固定値へ置き換える
_mark_downstream_done() {
  sed -i -e 's/^migrate_status=.*/migrate_status=done/' \
         -e 's/^check_status=.*/check_status=done/' \
         -e 's/^generate_completed_at=.*/generate_completed_at=2026-01-01T00:00:00Z/' "$WS/.rdc_state"
  grep -q '^migrate_status=' "$WS/.rdc_state" || echo "migrate_status=done" >> "$WS/.rdc_state"
  grep -q '^check_status=' "$WS/.rdc_state" || echo "check_status=done" >> "$WS/.rdc_state"
  # prepare-db も完了済み（status が build・migrate 以降の案内に進む状態）
  sed -i '/^import_status=/d' "$WS/.rdc_state"
  echo "import_status=done" >> "$WS/.rdc_state"
}

# Dockerfile 以外の生成物の内容と更新時刻の一覧
_snapshot_other_files() {
  ( cd "$WS" && find docker-compose.yml .env rdc-config.ru config themes files plugins \
      -type f -printf '%p %T@ %s\n' 2>/dev/null | sort && \
    sha256sum docker-compose.yml .env 2>/dev/null )
}

# ---- F1488: 保存済み設定を変更せず Dockerfile のみ再生成 ----

# RDC-REQ-F1488: 保存済みの generate 設定が regenerate の前後で変わらない
@test "[RDC-REQ-F1488] regenerate: 保存済みの generate 設定を変更しない" {
  mkdir -p "$WS/config"
  touch "$WS/config/queue.yml"
  _generate --bind-port 38999 --relative-url-root /redmine --extra-config-mount queue.yml --log-stdout
  cp "$WS/.rdc_state" "$BATS_TEST_TMPDIR/state.before"
  echo "FROM scratch" > "$WS/Dockerfile"
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  for key in redmine_bind relative_url_root extra_config_mounts deployment_build log_stdout \
             postgres_publish_port postgres_bind_host themes_container_path generate_status; do
    before=$(grep "^${key}=" "$BATS_TEST_TMPDIR/state.before" | cut -d= -f2- || true)
    [ "$(rdw_read_state "$WS" "$key")" = "$before" ]
  done
  grep -q 'bundle install' "$WS/Dockerfile"
  ! grep -q '^FROM scratch$' "$WS/Dockerfile"
}

# RDC-REQ-F1488: --deployment で生成したワークスペースでは bundle install --deployment の Dockerfile を再生成する
@test "[RDC-REQ-F1488] regenerate: --deployment で生成したワークスペースでは bundle install --deployment の Dockerfile になる" {
  printf 'GEM\n  remote: https://rubygems.org/\nBUNDLED WITH\n  2.4.0\n' > "$WS/Gemfile.lock"
  _generate --deployment
  echo "FROM scratch" > "$WS/Dockerfile"
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  grep -q 'bundle install --deployment$' "$WS/Dockerfile"
  [ "$(rdw_read_state "$WS" deployment_build)" = "true" ]
}

# RDC-REQ-F1488: 成功後、generate_completed_at が更新され Dockerfile の LABEL と一致する
@test "[RDC-REQ-F1488] regenerate: generate_completed_at を更新し Dockerfile の generate-id ラベルと一致させる" {
  _generate
  _mark_downstream_done
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  local new_id
  new_id=$(rdw_read_state "$WS" generate_completed_at)
  [ -n "$new_id" ]
  [ "$new_id" != "2026-01-01T00:00:00Z" ]
  # ヒアドキュメント内の ${var:+...} によりラベル値の引用符は出力されない（generate と同じ）
  grep -q "LABEL io.github.futuremine-tech.rdc.generate-id=\"\?${new_id}\"\?\$" "$WS/Dockerfile"
}

# RDC-REQ-F1488: deployment_build=true で Gemfile.lock が無い場合は失敗終了し、Dockerfile は変更されない
@test "[RDC-REQ-F1488] regenerate: deployment_build=true で Gemfile.lock が無い場合は失敗終了し export-gemfile-lock を案内する" {
  printf 'GEM\n  remote: https://rubygems.org/\nBUNDLED WITH\n  2.4.0\n' > "$WS/Gemfile.lock"
  _generate --deployment
  rm -f "$WS/Gemfile.lock"
  cp "$WS/Dockerfile" "$BATS_TEST_TMPDIR/Dockerfile.before"
  cd "$WS"
  run rdw regenerate
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "export-gemfile-lock"
  cmp "$WS/Dockerfile" "$BATS_TEST_TMPDIR/Dockerfile.before"
}

# ---- F1489: Dockerfile 以外を変更しない ----

# RDC-REQ-F1489: Dockerfile 以外の生成物の内容・更新時刻が変わらない
@test "[RDC-REQ-F1489] regenerate: Dockerfile 以外の生成物を変更しない" {
  mkdir -p "$WS/themes/mytheme" "$WS/config"
  touch "$WS/themes/mytheme/style.css"
  _generate --relative-url-root /redmine
  mkdir -p "$WS/plugins/p1"
  touch "$WS/plugins/p1/init.rb"
  _snapshot_other_files > "$BATS_TEST_TMPDIR/files.before"
  [ -s "$BATS_TEST_TMPDIR/files.before" ]
  sleep 1.1
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  _snapshot_other_files > "$BATS_TEST_TMPDIR/files.after"
  diff "$BATS_TEST_TMPDIR/files.before" "$BATS_TEST_TMPDIR/files.after"
}

# ---- F1490: pre_build.d/・post_build.d/ の反映 ----

# RDC-REQ-F1490: pre_build.d/・post_build.d/ を追加して regenerate すると、所定の位置に内容が挿入される
@test "[RDC-REQ-F1490] regenerate: pre_build.d/・post_build.d/ の内容が Dockerfile の所定の位置に挿入される" {
  _generate
  mkdir -p "$WS/pre_build.d" "$WS/post_build.d"
  echo "RUN echo pre-build-marker-F1490" > "$WS/pre_build.d/10-pre"
  echo "RUN echo post-build-marker-F1490" > "$WS/post_build.d/10-post"
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  local from_n pre_n bundle_n post_n
  from_n=$(grep -n '^FROM ' "$WS/Dockerfile" | head -1 | cut -d: -f1)
  pre_n=$(grep -n "pre-build-marker-F1490" "$WS/Dockerfile" | head -1 | cut -d: -f1)
  bundle_n=$(grep -n 'bundle install$' "$WS/Dockerfile" | head -1 | cut -d: -f1)
  post_n=$(grep -n "post-build-marker-F1490" "$WS/Dockerfile" | head -1 | cut -d: -f1)
  [ -n "$pre_n" ]
  [ -n "$post_n" ]
  [ "$pre_n" -gt "$from_n" ]
  [ "$pre_n" -lt "$bundle_n" ]
  [ "$post_n" -gt "$bundle_n" ]
}

# RDC-REQ-F1490: 両ディレクトリが存在しない・空の場合、挿入が無く generate 直後の Dockerfile と（生成時刻ラベルを除き）一致する
@test "[RDC-REQ-F1490] regenerate: pre_build.d/・post_build.d/ が存在しない・空の場合は挿入が無い（回帰確認）" {
  _generate
  grep -v 'generate-id' "$WS/Dockerfile" > "$BATS_TEST_TMPDIR/Dockerfile.generated"
  mkdir -p "$WS/pre_build.d" "$WS/post_build.d"
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  grep -v 'generate-id' "$WS/Dockerfile" > "$BATS_TEST_TMPDIR/Dockerfile.regenerated"
  diff "$BATS_TEST_TMPDIR/Dockerfile.generated" "$BATS_TEST_TMPDIR/Dockerfile.regenerated"
}

# ---- F1491: 構文検証 ----

# RDC-REQ-F1491: 構文エラー時は失敗終了しエラー内容を表示し、既存の Dockerfile が regenerate 前の内容のまま残る
@test "[RDC-REQ-F1491] regenerate: Dockerfile の構文エラー時は失敗終了し、既存の Dockerfile を保つ" {
  _generate
  mkdir -p "$WS/pre_build.d"
  echo "RUN echo pre-build-marker-F1491" > "$WS/pre_build.d/10-pre"
  cp "$WS/Dockerfile" "$BATS_TEST_TMPDIR/Dockerfile.before"
  cd "$WS"
  RDC_MOCK_DOCKERFILE_SYNTAX_INVALID=1 run rdw regenerate
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "syntax"
  cmp "$WS/Dockerfile" "$BATS_TEST_TMPDIR/Dockerfile.before"
  [ ! -e "$WS/Dockerfile.rdc-regenerate.bak" ]
}

# RDC-REQ-F1491: Buildx が --check 未対応の場合は検証をスキップして警告を表示し、成功終了する
@test "[RDC-REQ-F1491] regenerate: Buildx が --check 未対応の場合は検証をスキップし警告を表示して正常終了する" {
  _generate
  mkdir -p "$WS/pre_build.d"
  echo "RUN echo pre-build-marker-F1491b" > "$WS/pre_build.d/10-pre"
  cd "$WS"
  RDC_MOCK_BUILDX_CHECK_UNSUPPORTED=1 run rdw regenerate
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "does not support"
  grep -q "pre-build-marker-F1491b" "$WS/Dockerfile"
}

# ---- F1492: migrate/check の状態を変更しない ----

# RDC-REQ-F1492: migrate_status・check_status が regenerate の前後で変わらない
@test "[RDC-REQ-F1492] regenerate: migrate_status・check_status を変更しない" {
  _generate
  _mark_downstream_done
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" migrate_status)" = "done" ]
  [ "$(rdw_read_state "$WS" check_status)" = "done" ]
}

# ---- F1493: generate_status が done でない場合 ----

# RDC-REQ-F1493: generate_status が done でない場合は失敗終了し、先に generate が必要な旨を案内する
@test "[RDC-REQ-F1493] regenerate: generate 未実行の場合は失敗終了し generate を案内する（Dockerfile は作成されない）" {
  cd "$WS"
  run rdw regenerate
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "redmine-docker-workspace generate"
  [ ! -e "$WS/Dockerfile" ]
}

# RDC-REQ-F1493: ワークスペース外（未初期化）では失敗終了し、init を案内する
@test "[RDC-REQ-F1493] regenerate: ワークスペース外では失敗終了し init を案内する" {
  cd "$OUTSIDE"
  run rdw regenerate
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "Run 'init'"
}

# ---- F1494: 破壊的操作の確認の対象外 ----

# RDC-REQ-F1494: 非対話環境かつ --force なしでも、確認を求めずに成功終了する
@test "[RDC-REQ-F1494] regenerate: 非対話環境で --force なしでも確認を求めず成功終了する" {
  _generate
  _mark_downstream_done
  cd "$WS"
  unset RDC_FORCE || true
  run rdw regenerate < /dev/null
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -qi "confirm\|--force"
}

# ---- F1495: Usage ----

# RDC-REQ-F1495: --help が役割・他の生成物を変更しないこと・docker compose build の必要性を示す（ワークスペース外でも表示される）
@test "[RDC-REQ-F1495] regenerate --help: 役割・他の生成物を変更しないこと・docker compose build の必要性を示す" {
  cd "$OUTSIDE"
  run rdw regenerate --help
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "usage"
  echo "$output" | grep -q "Dockerfile"
  echo "$output" | grep -q "docker-compose.yml"
  echo "$output" | grep -q "docker compose build"
}

# ---- regenerate 後の status ----

# RDC-REQ-F1492: regenerate 後、.rdc_state の migrate_status・check_status は変わらず、status は（イメージが
# 最新の generate 出力に対応しなくなるため）既存どおり migrate・check を pending 表示にして build の後に migrate を案内する
@test "[RDC-REQ-F1492] regenerate 後の status: 保存値は変えず、build の後に migrate を案内する" {
  _generate
  _mark_downstream_done
  # 旧 generate_completed_at（2026-01-01T00:00:00Z）で作られたイメージが存在する状態
  cd "$WS"
  run rdw regenerate
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" migrate_status)" = "done" ]
  [ "$(rdw_read_state "$WS" check_status)" = "done" ]
  RDC_MOCK_IMAGE_EXISTS=true RDC_MOCK_IMAGE_GENERATE_ID=2026-01-01T00:00:00Z run rdw status
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "migrate[[:space:]]*pending"
  local next_action
  next_action=$(echo "$output" | sed -n '/--- Next Action ---/,$p')
  echo "$next_action" | grep -q "docker compose build"
  echo "$next_action" | grep -q "redmine-docker-workspace migrate"
  [ "$(rdw_read_state "$WS" migrate_status)" = "done" ]
  [ "$(rdw_read_state "$WS" check_status)" = "done" ]
}
