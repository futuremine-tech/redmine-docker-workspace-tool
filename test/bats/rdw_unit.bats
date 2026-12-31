#!/usr/bin/env bats
# test/bats/rdw_unit.bats
# 単体テスト: ModeResolver, StateStore, ComposeRenderer, ManifestBuilder
# 根拠要件: RDC-REQ-F0907, RDC-REQ-F0908, RDC-REQ-F0908A, RDC-REQ-F0910, RDC-REQ-F0912B, RDC-REQ-F0912C

source test/helpers/rdw_helpers.sh

setup() {
  source lib/rdc/state_store.bash
  source lib/rdc/mode_resolver.bash
  source lib/rdc/compose_renderer.bash
  source lib/rdc/manifest_builder.bash
  source lib/rdc/prepare_db_service.bash
  source lib/rdc/version_detector.bash
  source lib/rdc/generate_service.bash
  source lib/rdc/status_service.bash
  source lib/rdc/remove_plugin_service.bash
  source lib/rdc/info_service.bash
  WS=$(rdw_make_workspace)
}

teardown() {
  rm -rf "$WS"
}

# ---- ModeResolver#resolve ----

# RDC-REQ-F0907: --mode 未指定かつ mode 専用入力なしで new を既定採用する
@test "[RDC-REQ-F0907] ModeResolver: --mode 未指定・専用入力なしで new を採用する" {
  run mode_resolver_resolve
  [ "$status" -eq 0 ]
  [ "$output" = "new" ]
}

# RDC-REQ-F0908: --mode 未指定で passenger/workspace 専用入力がある場合は失敗する
@test "[RDC-REQ-F0908] ModeResolver: --mode 未指定・--redmine-root 指定は失敗する" {
  run mode_resolver_resolve --redmine-root /var/lib/redmine
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "mode"
}

# RDC-REQ-F0908A: workspace モードで --source 未指定を拒否する
@test "[RDC-REQ-F0908A] ModeResolver: --mode workspace で --source 未指定は失敗する" {
  run mode_resolver_resolve --mode workspace
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "source"
}

# RDC-REQ-F0908A: workspace モードで target と同一パスの --source を拒否する
@test "[RDC-REQ-F0908A] ModeResolver: --mode workspace で source と target が同一パスは失敗する" {
  cd "$WS"
  run mode_resolver_resolve --mode workspace --source "$WS"
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "same"
}

# ---- StateStore#reset_after_reinit ----

# RDC-REQ-F0907B: 同一 mode 再 init で下流状態を pending へ戻す
@test "[RDC-REQ-F0907B] StateStore: 同一 mode 再 init で下流状態が pending に戻る" {
  rdw_full_state_passenger "$WS"
  run state_store_reset_after_reinit "$WS"
  [ "$status" -eq 0 ]
  val=$(rdw_read_state "$WS" "generate_status")
  [ "$val" = "pending" ]
  val=$(rdw_read_state "$WS" "import_status")
  [ "$val" = "pending" ]
}

# RDC-REQ-F0907C: mode 相違時に clean 案内を返す前提データを保つ
@test "[RDC-REQ-F0907C] StateStore: mode 相違時の clean 案内メッセージを保持する" {
  rdw_init_state "$WS" "workspace_initialized=true" "mode=passenger" "init_status=done"
  run state_store_reset_after_reinit "$WS" "workspace"
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "clean"
}

# ---- mktemp呼び出しのTMPDIR尊重 (RDC-REQ-F1478) ----

# RDC-REQ-F1478: state_store_save・generate_service_write_db_password_to_envのmktemp呼び出しに
# /tmp固定の引数（-p、--tmpdir等）が渡っていないことを確認する（将来mktemp呼び出しが
# `mktemp /tmp/rdc.XXXXXX`のように固定パスへ変更され、TMPDIRを無視するようになる regression を防ぐ）。
# 他のmktemp呼び出し箇所（migrate_service.bash・prepare_db_service.bashの docker 実行結果ログ用）は
# 実Docker実行を伴うため本テストの対象外とし、設計時のソース調査（引数無しのbare `mktemp`であること）
# で確認済み（1H-DESIGN-F1477-proxy-env-and-build-tmpdir.md参照）。
@test "[RDC-REQ-F1478] mktemp呼び出しに/tmp固定の引数が渡っていない（state_store_save・generate_service_write_db_password_to_env）" {
  local call_log="$WS/.mktemp_call_log"
  : > "$call_log"
  mktemp() {
    printf '%s\n' "mktemp ${*}" >> "$call_log"
    command mktemp "$@"
  }

  # state_store_save の更新パス（既存キーあり）を踏ませる。.rdc_state に他のキーも存在させておく
  # （grep -v が全行除外して非ゼロ終了する既存の境界条件を本テストでは踏まない）
  state_store_save "$WS" "other_key" "x"
  state_store_save "$WS" "foo" "bar"
  state_store_save "$WS" "foo" "baz"
  [ "$(cat "$call_log")" = 'mktemp ' ]
  : > "$call_log"

  # generate_service_write_db_password_to_env の更新パス（既存DB_PASSWORDあり）を踏ませる。
  # .envに他の行も存在させておく（grep -v が全行除外して非ゼロ終了する既存の境界条件を
  # 本テストでは踏まない。state_store_saveと同型の境界条件がここにも存在する。別件 #216 の
  # スコープ外として報告済み）
  local env_file="$WS/.env"
  printf 'OTHER_VAR=x\nDB_PASSWORD=old\n' > "$env_file"
  generate_service_write_db_password_to_env "$env_file" "new"

  [ "$(cat "$call_log")" = 'mktemp ' ]
}

# ---- grep -v 全行除外時の異常終了バグ修正（STEP3で発見、#216対応に合わせて修正） ----

# [DESIGN] state_store_save: 対象キー1行のみの.rdc_stateを更新しても異常終了しない
# `run`で呼ぶとbats内部でerrexitが無効化され本来のバグが再現しないため、意図的に`run`を使わず
# 呼び出す（bin/redmine-docker-workspaceの`set -euo pipefail`下での呼び出しを模す）。
@test "[DESIGN] state_store_save: 対象キー1行のみの.rdc_stateを更新しても異常終了しない" {
  local state_file="$WS/.rdc_state"
  printf 'foo=bar\n' > "$state_file"
  set -e
  state_store_save "$WS" "foo" "baz"
  set +e
  val=$(rdw_read_state "$WS" "foo")
  [ "$val" = "baz" ]
  [ "$(wc -l < "$state_file")" -eq 1 ]
}

# [DESIGN] generate_service_write_db_password_to_env: DB_PASSWORD1行のみの.envを更新しても異常終了しない
@test "[DESIGN] generate_service_write_db_password_to_env: DB_PASSWORD1行のみの.envを更新しても異常終了しない" {
  local env_file="$WS/.env"
  printf 'DB_PASSWORD=old\n' > "$env_file"
  set -e
  generate_service_write_db_password_to_env "$env_file" "new"
  set +e
  grep -qF "DB_PASSWORD=new" "$env_file"
  [ "$(wc -l < "$env_file")" -eq 1 ]
}

# ---- ComposeRenderer#render_compose ----

# RDC-REQ-F0910: workspace-path ラベルを埋め込む
@test "[RDC-REQ-F0910] ComposeRenderer: workspace-path ラベルが compose 定義に含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "workspace-path"
}

# RDC-REQ-F0910: user: "999:<GID>" が compose 定義に含まれる
@test "[RDC-REQ-F0910] ComposeRenderer: user に UID 999 と generate 実行ユーザーの GID が設定される" {
  export RDC_WORKSPACE_PATH="$WS"
  local expected_gid
  expected_gid=$(id -g)
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "user: \"999:${expected_gid}\""
}

# RDC-REQ-F0910: RDC_CONTAINER_GID で GID を上書きできる
@test "[RDC-REQ-F0910] ComposeRenderer: RDC_CONTAINER_GID を指定すると user の GID がその値になる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_CONTAINER_GID="1234"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'user: "999:1234"'
}

# RDC-REQ-F0910A: PostgreSQL を既定では公開しない
@test "[RDC-REQ-F0910A] ComposeRenderer: PostgreSQL を既定ではホスト公開しない" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PG_PUBLISH_PORT=""
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qv "5432:"
}

# RDC-REQ-F0910B: 明示ポートをホスト公開ポートとして反映する
@test "[RDC-REQ-F0910B] ComposeRenderer: --db-publish-port を指定するとホスト公開ポートとして反映される" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PG_PUBLISH_PORT="15432"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "15432"
}

# RDC-REQ-F1499: RDC_POSTGRES_IMAGE 未設定時は既定の postgres:17-alpine を db サービスに描画する
@test "[RDC-REQ-F1499] ComposeRenderer: RDC_POSTGRES_IMAGE 未設定時は既定の postgres:17-alpine を描画する" {
  export RDC_WORKSPACE_PATH="$WS"
  unset RDC_POSTGRES_IMAGE
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE '^    image: postgres:17-alpine$'
}

# RDC-REQ-F1499: RDC_POSTGRES_IMAGE を指定するとその値を db サービスに描画する
@test "[RDC-REQ-F1499] ComposeRenderer: RDC_POSTGRES_IMAGE を指定するとその値を描画する" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_POSTGRES_IMAGE="postgres:16"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE '^    image: postgres:16$'
  ! echo "$output" | grep -q "postgres:17-alpine"
}

# RDC-REQ-F1462: db-bind-host 未指定時は既定でループバック(127.0.0.1)にバインドされる
@test "[RDC-REQ-F1462] ComposeRenderer: RDC_PG_BIND_HOST 未指定時は既定で127.0.0.1にバインドされる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PG_PUBLISH_PORT="15432"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"127.0.0.1:15432:5432"'
}

# RDC-REQ-F1462: RDC_PG_BIND_HOST を指定するとそのホストでバインドされる
@test "[RDC-REQ-F1462] ComposeRenderer: RDC_PG_BIND_HOST を指定するとそのホストでバインドされる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PG_PUBLISH_PORT="15432"
  export RDC_PG_BIND_HOST="0.0.0.0"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"0.0.0.0:15432:5432"'
}

# RDC-REQ-F1462: DB非公開時はRDC_PG_BIND_HOST指定有無に関わらずportsセクション自体が生成されない（回帰確認）
@test "[RDC-REQ-F1462] ComposeRenderer: db-publish-port未指定時はbind-host指定有無に関わらずportsセクションが生成されない" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PG_PUBLISH_PORT=""
  export RDC_PG_BIND_HOST="0.0.0.0"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "5432:"
}

# ---- ComposeRenderer: プロキシ環境変数継承 (RDC-REQ-F1477) ----

# RDC-REQ-F1477: HTTP_PROXY が単体で設定されている場合、build.args に参照として追加される
@test "[RDC-REQ-F1477] ComposeRenderer: HTTP_PROXY が設定されている場合はbuild.argsに参照として追加される" {
  export RDC_WORKSPACE_PATH="$WS"
  export HTTP_PROXY="http://proxy.example.com:8080"
  unset HTTPS_PROXY http_proxy https_proxy
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '^      args:$'
  echo "$output" | grep -qF 'HTTP_PROXY: ${HTTP_PROXY}'
}

# RDC-REQ-F1477: HTTPS_PROXY が単体で設定されている場合、build.args に参照として追加される
@test "[RDC-REQ-F1477] ComposeRenderer: HTTPS_PROXY が設定されている場合はbuild.argsに参照として追加される" {
  export RDC_WORKSPACE_PATH="$WS"
  unset HTTP_PROXY http_proxy https_proxy
  export HTTPS_PROXY="http://proxy.example.com:8080"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF 'HTTPS_PROXY: ${HTTPS_PROXY}'
}

# RDC-REQ-F1477: http_proxy（小文字）が単体で設定されている場合、build.args に参照として追加される
@test "[RDC-REQ-F1477] ComposeRenderer: http_proxy（小文字）が設定されている場合はbuild.argsに参照として追加される" {
  export RDC_WORKSPACE_PATH="$WS"
  unset HTTP_PROXY HTTPS_PROXY https_proxy
  export http_proxy="http://proxy.example.com:8080"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF 'http_proxy: ${http_proxy}'
}

# RDC-REQ-F1477: https_proxy（小文字）が単体で設定されている場合、build.args に参照として追加される
@test "[RDC-REQ-F1477] ComposeRenderer: https_proxy（小文字）が設定されている場合はbuild.argsに参照として追加される" {
  export RDC_WORKSPACE_PATH="$WS"
  unset HTTP_PROXY HTTPS_PROXY http_proxy
  export https_proxy="http://proxy.example.com:8080"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF 'https_proxy: ${https_proxy}'
}

# RDC-REQ-F1477: 4変数すべて設定されている場合、4行すべてがbuild.argsに含まれる
@test "[RDC-REQ-F1477] ComposeRenderer: 4変数すべて設定されている場合は4行すべてがbuild.argsに含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export HTTP_PROXY="http://proxy.example.com:8080"
  export HTTPS_PROXY="http://proxy.example.com:8080"
  export http_proxy="http://proxy.example.com:8080"
  export https_proxy="http://proxy.example.com:8080"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF 'HTTP_PROXY: ${HTTP_PROXY}'
  echo "$output" | grep -qF 'HTTPS_PROXY: ${HTTPS_PROXY}'
  echo "$output" | grep -qF 'http_proxy: ${http_proxy}'
  echo "$output" | grep -qF 'https_proxy: ${https_proxy}'
}

# RDC-REQ-F1477: プロキシ変数が未設定の場合はbuild.argsを追加しない（回帰確認）
@test "[RDC-REQ-F1477] ComposeRenderer: プロキシ変数が未設定の場合はbuild.argsを追加しない（回帰確認）" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/public/themes"
  unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q '^      args:$'
}

# RDC-REQ-F1477: needs_precompile時にRAILS_RELATIVE_URL_ROOTとプロキシ変数が共存する
@test "[RDC-REQ-F1477] ComposeRenderer: needs_precompile時にRAILS_RELATIVE_URL_ROOTとプロキシ変数が共存する" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/themes"
  export RDC_RELATIVE_URL_ROOT="/redmine"
  export HTTP_PROXY="http://proxy.example.com:8080"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF 'RAILS_RELATIVE_URL_ROOT: "/redmine"'
  echo "$output" | grep -qF 'HTTP_PROXY: ${HTTP_PROXY}'
  echo "$output" | grep -q '^      secrets:$'
  echo "$output" | grep -q 'secret_key_base:'
}

# RDC-REQ-F1477: build.argsの値はリテラル参照${VAR}であり値を解決しない
@test "[RDC-REQ-F1477] ComposeRenderer: build.argsの値はリテラル参照\${VAR}であり値を解決しない" {
  export RDC_WORKSPACE_PATH="$WS"
  export HTTP_PROXY="http://proxy.example.com:8080"
  unset HTTPS_PROXY http_proxy https_proxy
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -qF "http://proxy.example.com:8080"
  echo "$output" | grep -qF 'HTTP_PROXY: ${HTTP_PROXY}'
}

# RDC-REQ-F0910F: 通常 up で bundle install が走らない構成を生成する
@test "[RDC-REQ-F0910F] ComposeRenderer: 通常 up で bundle install が走らない構成を生成する" {
  export RDC_WORKSPACE_PATH="$WS"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qv "bundle install"
}

# RDC-REQ-F0910F: Dockerfile には generate ごとの build 判定用ラベルを埋め込める
@test "[RDC-REQ-F0910F] ComposeRenderer: Dockerfile に generate-id ラベルを含める" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_GENERATE_ID="2026-06-01T12:00:00Z"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'io.github.futuremine-tech.rdc.generate-id'
  echo "$output" | grep -q '2026-06-01T12:00:00Z'
}

# RDC-REQ-F0303A: build 時に config/database.yml を参照して adapter 依存を解決できる
@test "[RDC-REQ-F0303A] ComposeRenderer: Dockerfile は bundle install 時に config/database.yml を bind mount する" {
  export RDC_WORKSPACE_PATH="$WS"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'source=config/database.yml,target=/usr/src/redmine/config/database.yml,readonly'
}

# RDC-REQ-F0007: RedMica 3.1.x 以前は redmica/redmica:<tag> を使う（公式イメージ提供期間内）
@test "[RDC-REQ-F0007] ComposeRenderer: redmica 3.1.7 の Dockerfile は redmica/redmica:<tag> を FROM に使う" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PRODUCT="redmica"
  export RDC_TARGET_IMAGE_TAG="3.1.7"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '^FROM redmica/redmica:3.1.7$'
}

# RDC-REQ-F0007: image name resolver は RedMica 3.1.x → redmica/redmica を解決する
@test "[RDC-REQ-F0007] ComposeRenderer: redmica 3.1.7 の image 名を redmica/redmica:<tag> に解決する" {
  run compose_renderer_resolve_image_name redmica 3.1.7
  [ "$status" -eq 0 ]
  [ "$output" = "redmica/redmica:3.1.7" ]
}

# RedMica 3.2.0 以降は公式イメージが終了し futuremine/redmica を使う
@test "[DESIGN] ComposeRenderer: redmica 3.2.0 の image 名を futuremine/redmica:<tag> に解決する" {
  run compose_renderer_resolve_image_name redmica 3.2.0
  [ "$status" -eq 0 ]
  [ "$output" = "futuremine/redmica:3.2.0" ]
}

@test "[DESIGN] ComposeRenderer: redmica 4.0.0 の image 名を futuremine/redmica:<tag> に解決する" {
  run compose_renderer_resolve_image_name redmica 4.0.0
  [ "$status" -eq 0 ]
  [ "$output" = "futuremine/redmica:4.0.0" ]
}

@test "[DESIGN] ComposeRenderer: redmica latest の image 名を futuremine/redmica:latest に解決する" {
  run compose_renderer_resolve_image_name redmica latest
  [ "$status" -eq 0 ]
  [ "$output" = "futuremine/redmica:latest" ]
}

@test "[DESIGN] ComposeRenderer: redmica 3.2.0 の Dockerfile は futuremine/redmica:<tag> を FROM に使う" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PRODUCT="redmica"
  export RDC_TARGET_IMAGE_TAG="3.2.0"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '^FROM futuremine/redmica:3.2.0$'
}

# RDC-REQ-F1309: Redmine 7.0.0 以降は futuremine/redmine を優先する
@test "[RDC-REQ-F1309] ComposeRenderer: redmine 7.0.0 の image 名を futuremine/redmine:<tag> に解決する" {
  run compose_renderer_resolve_image_name redmine 7.0.0
  [ "$status" -eq 0 ]
  [ "$output" = "futuremine/redmine:7.0.0" ]
}

@test "[RDC-REQ-F1309] ComposeRenderer: redmine 6.1.3 の image 名を redmine:<tag>（公式）に解決する" {
  run compose_renderer_resolve_image_name redmine 6.1.3
  [ "$status" -eq 0 ]
  [ "$output" = "redmine:6.1.3" ]
}

@test "[RDC-REQ-F1309] ComposeRenderer: redmine latest の image 名を futuremine/redmine:latest に解決する" {
  run compose_renderer_resolve_image_name redmine latest
  [ "$status" -eq 0 ]
  [ "$output" = "futuremine/redmine:latest" ]
}

@test "[RDC-REQ-F1309] ComposeRenderer: --base-image futuremine/redmine:6.1.3 は自動選択を適用せずそのまま使う" {
  run compose_renderer_resolve_image_name explicit futuremine/redmine:6.1.3
  [ "$status" -eq 0 ]
  [ "$output" = "futuremine/redmine:6.1.3" ]
}

@test "[RDC-REQ-F1309] ComposeRenderer: --base-image redmine:7.0.0 は閾値判定を適用せず公式イメージのまま使う" {
  run compose_renderer_resolve_image_name explicit redmine:7.0.0
  [ "$status" -eq 0 ]
  [ "$output" = "redmine:7.0.0" ]
}

@test "[RDC-REQ-F1309] ComposeRenderer: redmine 7.0.0 の Dockerfile は futuremine/redmine:<tag> を FROM に使う" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_PRODUCT="redmine"
  export RDC_TARGET_IMAGE_TAG="7.0.0"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '^FROM futuremine/redmine:7.0.0$'
}

# RDC-REQ-F0354: fresh-db は force-recreate 付きで DB コンテナを起動する
@test "[RDC-REQ-F0354] PrepareDbService: fresh-db は force-recreate 付きで DB コンテナを起動する" {
  local fake_dir log_file
  fake_dir=$(mktemp -d)
  log_file="$fake_dir/docker.log"
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$FAKE_DOCKER_LOG"
case "$*" in
  *"compose up -d --force-recreate db"*)
    exit 0
    ;;
  *"compose exec -T db pg_isready -U redmine -d redmine"*)
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "$fake_dir/docker"
  export FAKE_DOCKER_LOG="$log_file"
  export PATH="$fake_dir:$PATH"
  export RDC_ALLOW_MOCK=0

  mkdir -p "$WS/compose"
  cat > "$WS/docker-compose.yml" <<'EOF'
services:
  db:
    image: postgres:17-alpine
EOF

  run prepare_db_service_initialize_fresh_db "$WS"
  [ "$status" -eq 0 ]
  grep -q -- "compose up -d --force-recreate db" "$log_file"
}

# RDC-REQ-F0312: themes path 検出は docker run 経由で安定して取得する
@test "[RDC-REQ-F0312] GenerateService: themes path 検出は docker run --rm で実行する" {
  local fake_dir log_file
  fake_dir=$(mktemp -d)
  log_file="$fake_dir/docker.log"
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$FAKE_DOCKER_LOG"
case "$1" in
  run)
    echo "/usr/src/redmine/themes"
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
EOF
  chmod +x "$fake_dir/docker"
  export FAKE_DOCKER_LOG="$log_file"
  export PATH="$fake_dir:$PATH"

  run generate_service_detect_themes_path explicit futuremine/redmica:3.2.0
  [ "$status" -eq 0 ]
  [ "$output" = "/usr/src/redmine/themes" ]
  grep -q -- "run --rm futuremine/redmica:3.2.0" "$log_file"
}

# ---- VersionDetector#detect_from_root ----

# RDC-REQ-F1413: VERSION ファイルが存在する場合はその内容を優先する（redmine）
@test "[RDC-REQ-F1413] VersionDetector: VERSION ファイルが存在する場合はその内容を返す（redmine）" {
  local root
  root=$(mktemp -d)
  echo "7.0.1" > "$root/VERSION"

  run version_detector_detect_from_root redmine "$root"
  [ "$status" -eq 0 ]
  [ "$output" = "7.0.1" ]
  rm -rf "$root"
}

# RDC-REQ-F1413: VERSION ファイルが無い場合は lib/redmine/version.rb から MAJOR.MINOR.TINY を組み立てる
@test "[RDC-REQ-F1413] VersionDetector: VERSION 無し・lib/redmine/version.rb からバージョンを組み立てる（redmine）" {
  local root
  root=$(mktemp -d)
  mkdir -p "$root/lib/redmine"
  cat > "$root/lib/redmine/version.rb" <<'EOF'
module Redmine
  module VERSION
    MAJOR = 6
    MINOR = 1
    TINY  = 2
  end
end
EOF

  run version_detector_detect_from_root redmine "$root"
  [ "$status" -eq 0 ]
  [ "$output" = "6.1.2" ]
  rm -rf "$root"
}

# RDC-REQ-F1413: RedMica は VERSION が無い場合 lib/redmica/version.rb を優先する（lib/redmine/version.rb は無視）
@test "[RDC-REQ-F1413] VersionDetector: VERSION 無し・RedMica は lib/redmica/version.rb を使う" {
  local root
  root=$(mktemp -d)
  mkdir -p "$root/lib/redmica" "$root/lib/redmine"
  cat > "$root/lib/redmica/version.rb" <<'EOF'
module RedMica
  module VERSION
    MAJOR = 3
    MINOR = 2
    TINY  = 4
  end
end
EOF
  cat > "$root/lib/redmine/version.rb" <<'EOF'
module Redmine
  module VERSION
    MAJOR = 6
    MINOR = 0
    TINY  = 6
  end
end
EOF

  run version_detector_detect_from_root redmica "$root"
  [ "$status" -eq 0 ]
  [ "$output" = "3.2.4" ]
  rm -rf "$root"
}

# RDC-REQ-F1413: 何も見つからない場合は unknown を返す
@test "[RDC-REQ-F1413] VersionDetector: VERSION も version.rb も無い場合は unknown を返す" {
  local root
  root=$(mktemp -d)

  run version_detector_detect_from_root redmine "$root"
  [ "$status" -eq 0 ]
  [ "$output" = "unknown" ]
  rm -rf "$root"
}

# ---- VersionDetector#detect_product_from_root (RDC-REQ-F1444) ----

# RDC-REQ-F1444: lib/redmica/version.rb が存在する場合は redmica と判定する
@test "[RDC-REQ-F1444] VersionDetector: lib/redmica/version.rb が存在する場合は redmica と判定する" {
  local root
  root=$(mktemp -d)
  mkdir -p "$root/lib/redmica"
  touch "$root/lib/redmica/version.rb"

  run version_detector_detect_product_from_root "$root"
  [ "$status" -eq 0 ]
  [ "$output" = "redmica" ]
  rm -rf "$root"
}

# RDC-REQ-F1444: redmica.gemspec が存在する場合は redmica と判定する
@test "[RDC-REQ-F1444] VersionDetector: redmica.gemspec が存在する場合は redmica と判定する" {
  local root
  root=$(mktemp -d)
  touch "$root/redmica.gemspec"

  run version_detector_detect_product_from_root "$root"
  [ "$status" -eq 0 ]
  [ "$output" = "redmica" ]
  rm -rf "$root"
}

# RDC-REQ-F1444: どちらも無い場合は redmine と判定する
@test "[RDC-REQ-F1444] VersionDetector: redmica の手がかりが無い場合は redmine と判定する" {
  local root
  root=$(mktemp -d)

  run version_detector_detect_product_from_root "$root"
  [ "$status" -eq 0 ]
  [ "$output" = "redmine" ]
  rm -rf "$root"
}

# ---- GenerateService: base_image_digest / redmine_version の .rdc_state 保存 ----

# RDC-REQ-F0407(是正): docker inspect の RepoDigests から base_image_digest を .rdc_state へ保存する
@test "[RDC-REQ-F0407] GenerateService: pull直後に RepoDigests から base_image_digest を .rdc_state へ保存する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" "dbdump_status=done" \
    "generate_status=pending"
  local fake_dir log_file
  fake_dir=$(mktemp -d)
  log_file="$fake_dir/docker.log"
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$FAKE_DOCKER_LOG"
case "$1" in
  pull) exit 0 ;;
  inspect) echo "futuremine/redmine@sha256:realdigest000111222" ;;
  create) echo "mock-container" ;;
  cp)
    dest="${*: -1}"
    mkdir -p "$(dirname "$dest")"
    echo "dummy" > "$dest"
    ;;
  rm) exit 0 ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$fake_dir/docker"
  export FAKE_DOCKER_LOG="$log_file"
  export PATH="$fake_dir:$PATH"
  # RDC_ALLOW_MOCK=1 が設定されていると docker inspect 自体を呼ばず unknown になる
  # （scripts/run-bats.sh 経由の実行では既定で export されているため、このテストでは明示的に外す）
  unset RDC_ALLOW_MOCK

  run generate_service_extract_configuration_example "$WS" redmine 6.1.2
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" base_image_digest)" = "futuremine/redmine@sha256:realdigest000111222" ]
}

# RDC-REQ-F0407(是正): docker inspect の --format には RepoDigests 優先・.Id フォールバックの
# 両方が1回の呼び出しに埋め込まれる（フォールバック判定は docker 側の Go template が行うため、
# bash 側は format 引数の内容と、出力をそのまま保存することだけを検証する）
@test "[RDC-REQ-F0407] GenerateService: docker inspect の --format に RepoDigests 優先・.Id フォールバックの両方を渡す" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" "dbdump_status=done" \
    "generate_status=pending"
  local fake_dir log_file
  fake_dir=$(mktemp -d)
  log_file="$fake_dir/docker.log"
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$FAKE_DOCKER_LOG"
case "$1" in
  pull) exit 0 ;;
  # RepoDigests が無いケースを模した戻り値（実際の分岐は docker の Go template が行う）
  inspect) echo "sha256:localimageid333444" ;;
  create) echo "mock-container" ;;
  cp)
    dest="${*: -1}"
    mkdir -p "$(dirname "$dest")"
    echo "dummy" > "$dest"
    ;;
  rm) exit 0 ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$fake_dir/docker"
  export FAKE_DOCKER_LOG="$log_file"
  export PATH="$fake_dir:$PATH"
  unset RDC_ALLOW_MOCK

  run generate_service_extract_configuration_example "$WS" redmine 6.1.2
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" base_image_digest)" = "sha256:localimageid333444" ]
  grep -qF -- "inspect --format={{if .RepoDigests}}{{index .RepoDigests 0}}{{else}}{{.Id}}{{end}}" "$log_file"
}

# RDC-REQ-F1413: docker cp で取得した VERSION の内容を redmine_version として .rdc_state へ保存する
@test "[RDC-REQ-F1413] GenerateService: docker cp した VERSION の内容を redmine_version として保存する" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=latest" "init_status=done" "dbdump_status=done" \
    "generate_status=pending"
  local fake_dir
  fake_dir=$(mktemp -d)
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  pull) exit 0 ;;
  inspect) echo "sha256:unused" ;;
  create) echo "mock-container" ;;
  cp)
    dest="${*: -1}"
    case "$dest" in
      *VERSION)
        mkdir -p "$(dirname "$dest")"
        printf '7.0.4' > "$dest"
        ;;
      *lib/redmine/version.rb|*lib/redmica/version.rb)
        exit 1
        ;;
      *)
        # configuration.yml.example / additional_environment.rb.example（本テストの対象外）
        mkdir -p "$(dirname "$dest")"
        echo "dummy" > "$dest"
        ;;
    esac
    ;;
  rm) exit 0 ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$fake_dir/docker"
  export PATH="$fake_dir:$PATH"
  unset RDC_ALLOW_MOCK

  run generate_service_extract_configuration_example "$WS" redmine latest
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" redmine_version)" = "7.0.4" ]
}

# RDC-REQ-F1444, F1447: explicit時（product=""渡し、.rdc_stateのproductも空）でもRedMicaベース
# イメージなら、base Redmineのバージョンへフォールバックせず、正しくRedMicaのバージョン・
# 製品種別を検出し、.rdc_stateのproductへ書き込む（opbaseで実際に見つかったバグの再現）
@test "[RDC-REQ-F1444][RDC-REQ-F1447] GenerateService: explicit時でもRedMicaイメージのバージョン・製品種別を正しく検出しproductへ書き込む" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "image_source=explicit" \
    "image_ref=futuremine/redmica:4.1.3" "product=" "init_status=done" \
    "dbdump_status=done" "generate_status=pending"
  local fake_dir
  fake_dir=$(mktemp -d)
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  pull) exit 0 ;;
  inspect) echo "sha256:unused" ;;
  create) echo "mock-container" ;;
  cp)
    dest="${*: -1}"
    case "$dest" in
      *VERSION)
        exit 1
        ;;
      *lib/redmica/version.rb)
        mkdir -p "$(dirname "$dest")"
        cat > "$dest" <<'RB'
module RedMica
  module VERSION
    MAJOR = 4
    MINOR = 1
    TINY  = 3
  end
end
RB
        ;;
      *lib/redmine/version.rb)
        mkdir -p "$(dirname "$dest")"
        cat > "$dest" <<'RB'
module Redmine
  module VERSION
    MAJOR = 6
    MINOR = 1
    TINY  = 3
  end
end
RB
        ;;
      *)
        mkdir -p "$(dirname "$dest")"
        echo "dummy" > "$dest"
        ;;
    esac
    ;;
  rm) exit 0 ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$fake_dir/docker"
  export PATH="$fake_dir:$PATH"
  unset RDC_ALLOW_MOCK
  unset RDC_STATE_product

  # generate_service_run() が explicit モードで product にレンダリング用の "explicit" を渡すのを再現する
  run generate_service_extract_configuration_example "$WS" explicit "futuremine/redmica:4.1.3"
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" redmine_version)" = "4.1.3" ]
  [ "$(rdw_read_state "$WS" product)" = "redmica" ]
}

# RDC-REQ-F1444: presetモード（.rdc_stateのproductが既に設定済み）では検出結果で上書きしない
@test "[RDC-REQ-F1444] GenerateService: presetモードでは既存のproductを検出結果で上書きしない" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "product=redmine" \
    "target_image_tag=latest" "init_status=done" "dbdump_status=done" \
    "generate_status=pending"
  local fake_dir
  fake_dir=$(mktemp -d)
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  pull) exit 0 ;;
  inspect) echo "sha256:unused" ;;
  create) echo "mock-container" ;;
  cp)
    dest="${*: -1}"
    case "$dest" in
      *VERSION)
        mkdir -p "$(dirname "$dest")"
        printf '7.0.4' > "$dest"
        ;;
      *lib/redmine/version.rb|*lib/redmica/version.rb)
        exit 1
        ;;
      *)
        mkdir -p "$(dirname "$dest")"
        echo "dummy" > "$dest"
        ;;
    esac
    ;;
  rm) exit 0 ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$fake_dir/docker"
  export PATH="$fake_dir:$PATH"
  unset RDC_ALLOW_MOCK
  export RDC_STATE_product="redmine"

  run generate_service_extract_configuration_example "$WS" redmine latest
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" product)" = "redmine" ]
}

# RDC-REQ-F1413: モックスキップ経路（RDC_MOCK_SKIP_IMAGE_EXTRACT）では unknown を保存する
@test "[RDC-REQ-F1413] GenerateService: RDC_MOCK_SKIP_IMAGE_EXTRACT 時は redmine_version/base_image_digest ともに unknown" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=passenger" "product=redmine" \
    "target_image_tag=6.1.2" "init_status=done" "dbdump_status=done" \
    "generate_status=pending"
  export RDC_ALLOW_MOCK=1
  export RDC_MOCK_SKIP_IMAGE_EXTRACT=1

  run generate_service_extract_configuration_example "$WS" redmine 6.1.2
  [ "$status" -eq 0 ]
  [ "$(rdw_read_state "$WS" redmine_version)" = "unknown" ]
  [ "$(rdw_read_state "$WS" base_image_digest)" = "unknown" ]
  unset RDC_ALLOW_MOCK RDC_MOCK_SKIP_IMAGE_EXTRACT
}

# ---- ManifestBuilder#build_success ----

# RDC-REQ-F0912B: 成功 manifest に必要な情報が含まれる
@test "[RDC-REQ-F0912B] ManifestBuilder: 成功 manifest に base_image_digest, migrate, check, target 情報が含まれる" {
  rdw_full_state_passenger "$WS"
  run manifest_builder_build_success "$WS" "sha256:abc123" "redmineup_tags@unknown"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"base_image_digest": "sha256:abc123"'
  echo "$output" | grep -q "migrate"
  echo "$output" | grep -q "check"
  echo "$output" | grep -q "passed"
}

# RDC-REQ-F0912C: 失敗時と成功時の status が混同しない
@test "[RDC-REQ-F0912C] ManifestBuilder: 失敗 manifest の status は passed にならない" {
  rdw_full_state_passenger "$WS"
  run manifest_builder_build_failure "$WS" "HTTP timeout"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qv '"status": "passed"'
  echo "$output" | grep -q "failed"
}

# RDC-REQ-F1457: 成功 manifest の target フィールドは <product>:<target_image_tag> ではなく
# base_image_tag の値そのもの（futuremine優先判定等を経た実際のイメージ参照）を格納する
@test "[RDC-REQ-F1457] ManifestBuilder: 成功 manifest の target フィールドは base_image_tag の値である" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "image_source=preset" \
    "product=redmine" "target_image_tag=7.0.0" "image_ref=redmine:7.0.0" \
    "base_image_tag=futuremine/redmine:7.0.0" \
    "init_status=done" "dbdump_status=done" "generate_status=done" \
    "migrate_status=done" "check_status=pending"
  run manifest_builder_build_success "$WS" "sha256:abc123" ""
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"target": "futuremine/redmine:7.0.0"'
  ! echo "$output" | grep -q '"target": "redmine:7.0.0"'
}

# RDC-REQ-F1457: 失敗 manifest の target フィールドも base_image_tag の値である
@test "[RDC-REQ-F1457] ManifestBuilder: 失敗 manifest の target フィールドは base_image_tag の値である" {
  rdw_init_state "$WS" \
    "workspace_initialized=true" "mode=new" "image_source=preset" \
    "product=redmine" "target_image_tag=7.0.0" "image_ref=redmine:7.0.0" \
    "base_image_tag=futuremine/redmine:7.0.0" \
    "init_status=done" "dbdump_status=done" "generate_status=done" \
    "migrate_status=done" "check_status=pending"
  run manifest_builder_build_failure "$WS" "HTTP timeout"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"target": "futuremine/redmine:7.0.0"'
}

# ---- StateStore#state_store_find_workspace_root ----

# RDC-REQ-F0101A: ワークスペースルートに .rdc_state がある場合にそのパスを返す
@test "[RDC-REQ-F0101A] StateStore: ワークスペースルートに .rdc_state がある場合にそのパスを返す" {
  touch "$WS/.rdc_state"
  cd "$WS"
  run state_store_find_workspace_root
  [ "$status" -eq 0 ]
  [ "$output" = "$WS" ]
}

# RDC-REQ-F0101A: サブディレクトリからでも .rdc_state のあるルートを返す
@test "[RDC-REQ-F0101A] StateStore: サブディレクトリからでも上位の .rdc_state を返す" {
  touch "$WS/.rdc_state"
  mkdir -p "$WS/plugins/sub"
  cd "$WS/plugins/sub"
  run state_store_find_workspace_root
  [ "$status" -eq 0 ]
  [ "$output" = "$WS" ]
}

# RDC-REQ-F0101A: .rdc_state が存在しない場合は失敗する
@test "[RDC-REQ-F0101A] StateStore: .rdc_state が存在しない場合は非ゼロで終了する" {
  cd "$WS"
  run state_store_find_workspace_root
  [ "$status" -ne 0 ]
}

# ---- ComposeRenderer: RAILS_RELATIVE_URL_ROOT ----

# RDC-REQ-F0314: --relative-url-root 指定時に RAILS_RELATIVE_URL_ROOT が compose に含まれる
@test "[RDC-REQ-F0314] ComposeRenderer: RDC_RELATIVE_URL_ROOT=/redmine のとき compose に RAILS_RELATIVE_URL_ROOT が含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_RELATIVE_URL_ROOT="/redmine"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "RAILS_RELATIVE_URL_ROOT"
  echo "$output" | grep -q '"/redmine"'
  echo "$output" | grep -q "rdc-config.ru:/usr/src/redmine/config.ru:ro"
}

# RDC-REQ-F0314: --relative-url-root 省略時は RAILS_RELATIVE_URL_ROOT が compose に含まれない
@test "[RDC-REQ-F0314] ComposeRenderer: RDC_RELATIVE_URL_ROOT 未設定のとき compose に RAILS_RELATIVE_URL_ROOT が含まれない" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_RELATIVE_URL_ROOT=""
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qv "RAILS_RELATIVE_URL_ROOT"
  echo "$output" | grep -qv "rdc-config.ru:/usr/src/redmine/config.ru:ro"
}

# RDC-REQ-F0314: relative-url-root 用 Rackup は map でアプリをサブパスへマウントする
@test "[RDC-REQ-F0314] ComposeRenderer: rackup は RAILS_RELATIVE_URL_ROOT を map して run Rails.application する" {
  export RDC_RELATIVE_URL_ROOT="/redmine"
  run compose_renderer_render_rackup
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "ENV.fetch('RAILS_RELATIVE_URL_ROOT'"
  echo "$output" | grep -q "map relative_url"
  echo "$output" | grep -q "run Rails.application"
}

# ---- ComposeRenderer: extra-config-mount ----

# RDC-REQ-F1301: RDC_EXTRA_CONFIG_MOUNTS 指定時に該当 volumes 行が含まれる
@test "[RDC-REQ-F1301] ComposeRenderer: RDC_EXTRA_CONFIG_MOUNTS=queue.yml のとき compose に bind mount 行が含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_EXTRA_CONFIG_MOUNTS="queue.yml"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "config/queue.yml:/usr/src/redmine/config/queue.yml"
}

# RDC-REQ-F1301: カンマ区切り複数指定で両方の volumes 行が含まれる
@test "[RDC-REQ-F1301] ComposeRenderer: RDC_EXTRA_CONFIG_MOUNTS=queue.yml,recurring.yml のとき両方が含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_EXTRA_CONFIG_MOUNTS="queue.yml,recurring.yml"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "config/queue.yml:/usr/src/redmine/config/queue.yml"
  echo "$output" | grep -q "config/recurring.yml:/usr/src/redmine/config/recurring.yml"
}

# RDC-REQ-F1301: RDC_EXTRA_CONFIG_MOUNTS 未設定のとき追加行が含まれない
@test "[RDC-REQ-F1301] ComposeRenderer: RDC_EXTRA_CONFIG_MOUNTS 未設定のとき追加 volumes 行が含まれない" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_EXTRA_CONFIG_MOUNTS=""
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qv "/usr/src/redmine/config/queue.yml"
}

# ---- ComposeRenderer: additional_environment.rb (F1308) ----

# RDC-REQ-F1308: additional_environment.rb の bind mount 行が常に含まれる
@test "[RDC-REQ-F1308] ComposeRenderer: additional_environment.rb の bind mount 行が常に含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "config/additional_environment.rb:/usr/src/redmine/config/additional_environment.rb"
}

# ---- GenerateService: write_additional_environment_rb (F1307) ----

# RDC-REQ-F1307: 未存在時にプレースホルダを生成する
@test "[RDC-REQ-F1307] GenerateService: additional_environment.rb 未存在時にプレースホルダを生成する" {
  mkdir -p "$WS/config"
  run generate_service_write_additional_environment_rb "$WS/config"
  [ "$status" -eq 0 ]
  [ -f "$WS/config/additional_environment.rb" ]
}

# RDC-REQ-F1307: 既存ファイルを上書きしない
@test "[RDC-REQ-F1307] GenerateService: additional_environment.rb 既存時は上書きしない" {
  mkdir -p "$WS/config"
  echo "config.log_level = :debug" > "$WS/config/additional_environment.rb"
  run generate_service_write_additional_environment_rb "$WS/config"
  [ "$status" -eq 0 ]
  grep -q "config.log_level = :debug" "$WS/config/additional_environment.rb"
}

# ---- PrepareDbService: --from-external-db PGPASSWORD 挙動 ----

# RDC-REQ-F0351B: database.yml に password があれば PGPASSWORD を pg_dump へ渡す
@test "[RDC-REQ-F0351B] PrepareDbService: database.yml の password を PGPASSWORD として pg_dump へ渡す" {
  unset RDC_ALLOW_MOCK PGPASSWORD
  prepare_db_service_reset_db_volume() { return 0; }
  prepare_db_service_restore_dump() { return 0; }

  local fake_root="$WS/fake_redmine"
  mkdir -p "$fake_root/config"
  cat > "$fake_root/config/database.yml" <<'EOF'
production:
  adapter: postgresql
  host: localhost
  database: redmine
  username: redmine
  password: s3cretpw
EOF

  local fake_bin log_file
  fake_bin=$(mktemp -d)
  log_file="$fake_bin/pg_dump.log"
  cat > "$fake_bin/pg_dump" <<PGEOF
#!/usr/bin/env bash
echo "PGPASSWORD=\${PGPASSWORD:-__NOT_SET__}" >> "$log_file"
prev=""
for arg in "\$@"; do
  if [[ "\$prev" == "-f" ]]; then touch "\$arg"; break; fi
  prev="\$arg"
done
exit 0
PGEOF
  chmod +x "$fake_bin/pg_dump"
  export PATH="$fake_bin:$PATH"
  export RDC_STATE_redmine_root="$fake_root"
  export RDC_LOG_FILE="$WS/test.log"

  prepare_db_service_prepare_from_external_db "$WS"
  local result=$?
  [ "$result" -eq 0 ]
  grep -q "PGPASSWORD=s3cretpw" "$log_file"
  rm -rf "$fake_bin"
}

# RDC-REQ-F0351B: database.yml に password がなければ PGPASSWORD なしで pg_dump を呼ぶ
@test "[RDC-REQ-F0351B] PrepareDbService: database.yml に password がなければ PGPASSWORD なしで pg_dump を呼ぶ" {
  unset RDC_ALLOW_MOCK PGPASSWORD
  prepare_db_service_reset_db_volume() { return 0; }
  prepare_db_service_restore_dump() { return 0; }

  local fake_root="$WS/fake_redmine"
  mkdir -p "$fake_root/config"
  cat > "$fake_root/config/database.yml" <<'EOF'
production:
  adapter: postgresql
  host: localhost
  database: redmine
  username: redmine
EOF

  local fake_bin log_file
  fake_bin=$(mktemp -d)
  log_file="$fake_bin/pg_dump.log"
  cat > "$fake_bin/pg_dump" <<PGEOF
#!/usr/bin/env bash
echo "PGPASSWORD=\${PGPASSWORD:-__NOT_SET__}" >> "$log_file"
prev=""
for arg in "\$@"; do
  if [[ "\$prev" == "-f" ]]; then touch "\$arg"; break; fi
  prev="\$arg"
done
exit 0
PGEOF
  chmod +x "$fake_bin/pg_dump"
  export PATH="$fake_bin:$PATH"
  export RDC_STATE_redmine_root="$fake_root"
  export RDC_LOG_FILE="$WS/test.log"

  prepare_db_service_prepare_from_external_db "$WS"
  local result=$?
  [ "$result" -eq 0 ]
  grep -q "PGPASSWORD=__NOT_SET__" "$log_file"
  rm -rf "$fake_bin"
}

# ---- PrepareDbService: psqlフォールバックのエラー可視化 (#238) ----

# prepare_db_service_announce_psql_fallback: pg_restore失敗時にpsqlへ切り替える旨をstderrへ出力する
@test "[#238] PrepareDbService: psqlフォールバックへ切り替える旨をstderrへ出力する" {
  run prepare_db_service_announce_psql_fallback
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "psql"
}

# prepare_db_service_report_psql_fallback_result: psql成功（エラー無し）時はrestore_ok相当で
# 成功を返し、WARNINGは出力しない
@test "[#238] PrepareDbService: psqlが全文成功した場合はWARNINGを出力せず成功を返す" {
  local stderr_file
  stderr_file=$(mktemp)
  : > "$stderr_file"
  run prepare_db_service_report_psql_fallback_result 0 "$stderr_file"
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "WARNING"
  rm -f "$stderr_file"
}

# prepare_db_service_report_psql_fallback_result: psqlはexit 0だが一部の文がERROR:を出した場合、
# 成功は維持しつつWARNINGとして件数・内容を出力する
@test "[#238] PrepareDbService: psqlが一部エラーを含みつつ成功した場合はWARNINGで件数と内容を出力する" {
  local stderr_file
  stderr_file=$(mktemp)
  cat > "$stderr_file" <<'EOF'
psql:dump.sql:12: ERROR: role "original_owner" does not exist
psql:dump.sql:45: ERROR: extension "pg_trgm" already exists
EOF
  run prepare_db_service_report_psql_fallback_result 0 "$stderr_file"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "WARNING"
  echo "$output" | grep -q "2"
  echo "$output" | grep -q "original_owner"
  rm -f "$stderr_file"
}

# prepare_db_service_report_psql_fallback_result: psql自体が失敗（exit非0）した場合は失敗を返し、
# stderr全体を表示する
@test "[#238] PrepareDbService: psql自体が失敗した場合は失敗を返しstderrを表示する" {
  local stderr_file
  stderr_file=$(mktemp)
  echo "psql: error: connection to server failed" > "$stderr_file"
  run prepare_db_service_report_psql_fallback_result 1 "$stderr_file"
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "connection to server failed"
  rm -f "$stderr_file"
}

# ---- ComposeRenderer: assets:precompile (RDC-REQ-F0303G / F0303H) ----

# RDC-REQ-F0303G: テーマパスが /usr/src/redmine/themes のとき Dockerfile に assets:precompile が含まれる
@test "[RDC-REQ-F0303G] ComposeRenderer: themes=/usr/src/redmine/themes のとき Dockerfile に assets:precompile が含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/themes"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "assets:precompile"
}

# RDC-REQ-F0303G: テーマパスが /usr/src/redmine/themes のとき Dockerfile に ARG RAILS_RELATIVE_URL_ROOT が含まれる
@test "[RDC-REQ-F0303G] ComposeRenderer: themes=/usr/src/redmine/themes のとき Dockerfile に ARG RAILS_RELATIVE_URL_ROOT が含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/themes"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "ARG RAILS_RELATIVE_URL_ROOT"
}

# RDC-REQ-F0303G: テーマパスが /usr/src/redmine/public/themes のとき Dockerfile に assets:precompile が含まれない
@test "[RDC-REQ-F0303G] ComposeRenderer: themes=/usr/src/redmine/public/themes のとき Dockerfile に assets:precompile が含まれない" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/public/themes"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -qv "assets:precompile"
}

# RDC-REQ-F0303G: --deployment 時もテーマパスが /usr/src/redmine/themes なら Dockerfile に assets:precompile が含まれる
@test "[RDC-REQ-F0303G] ComposeRenderer: deployment=true かつ themes=/usr/src/redmine/themes のとき Dockerfile に assets:precompile が含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/themes"
  export RDC_DEPLOYMENT_BUILD="true"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "assets:precompile"
  unset RDC_DEPLOYMENT_BUILD
}

# ---- ComposeRenderer: build hook ドロップインディレクトリ (RDC-REQ-F1482 / F1483) ----

# RDC-REQ-F1482: pre_build.d/ の複数ファイルが、ファイル名の昇順に結合されて FROM 直後に挿入される
@test "[RDC-REQ-F1482] ComposeRenderer: pre_build.d/ の複数ファイルがファイル名の昇順で FROM 直後に挿入される" {
  export RDC_WORKSPACE_PATH="$WS"
  mkdir -p "$WS/pre_build.d"
  echo "RUN echo marker-second" > "$WS/pre_build.d/20-second"
  echo "RUN echo marker-first" > "$WS/pre_build.d/10-first"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  local from_n first_n second_n cjk_n
  from_n=$(echo "$output" | grep -n '^FROM ' | head -1 | cut -d: -f1)
  first_n=$(echo "$output" | grep -n "marker-first" | head -1 | cut -d: -f1)
  second_n=$(echo "$output" | grep -n "marker-second" | head -1 | cut -d: -f1)
  cjk_n=$(echo "$output" | grep -n "Install CJK fonts" | head -1 | cut -d: -f1)
  [ -n "$first_n" ]
  [ -n "$second_n" ]
  [ "$first_n" -gt "$from_n" ]
  [ "$first_n" -lt "$second_n" ]
  [ "$second_n" -lt "$cjk_n" ]
}

# RDC-REQ-F1482: --deployment 指定 build でも同じ pre_build.d/ が FROM 直後に挿入される
@test "[RDC-REQ-F1482] ComposeRenderer: deployment build でも pre_build.d/ の内容が FROM 直後に挿入される" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_DEPLOYMENT_BUILD="true"
  mkdir -p "$WS/pre_build.d"
  echo "RUN echo marker-deploy" > "$WS/pre_build.d/10-a"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  local from_n marker_n cjk_n
  from_n=$(echo "$output" | grep -n '^FROM ' | head -1 | cut -d: -f1)
  marker_n=$(echo "$output" | grep -n "marker-deploy" | head -1 | cut -d: -f1)
  cjk_n=$(echo "$output" | grep -n "Install CJK fonts" | head -1 | cut -d: -f1)
  [ -n "$marker_n" ]
  [ "$marker_n" -gt "$from_n" ]
  [ "$marker_n" -lt "$cjk_n" ]
  unset RDC_DEPLOYMENT_BUILD
}

# RDC-REQ-F1482/F1483: ディレクトリが存在しない場合・空の場合、出力は既存の内容と変わらない（回帰確認）
@test "[RDC-REQ-F1482] ComposeRenderer: pre_build.d/・post_build.d/ が存在しない・空の場合、出力が変わらない（回帰確認）" {
  export RDC_WORKSPACE_PATH="$WS"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  local baseline="$output"
  local from_n next_line
  from_n=$(echo "$baseline" | grep -n '^FROM ' | head -1 | cut -d: -f1)
  next_line=$(echo "$baseline" | sed -n "$((from_n + 2))p")
  [[ "$next_line" == "# Install CJK fonts"* ]]
  mkdir -p "$WS/pre_build.d" "$WS/post_build.d"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  [ "$output" = "$baseline" ]
}

# RDC-REQ-F1482: 名前が . で始まるファイル・.bak で終わるファイル・サブディレクトリ内のファイルは挿入されない
@test "[RDC-REQ-F1482] ComposeRenderer: .始まり・.bak終わりのファイルとサブディレクトリ内のファイルは挿入されない" {
  export RDC_WORKSPACE_PATH="$WS"
  mkdir -p "$WS/pre_build.d/sub"
  echo "RUN echo marker-ok" > "$WS/pre_build.d/10-ok"
  echo "RUN echo marker-hidden" > "$WS/pre_build.d/.hidden"
  echo "RUN echo marker-backup" > "$WS/pre_build.d/10-ok.bak"
  echo "RUN echo marker-sub" > "$WS/pre_build.d/sub/20-sub"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "marker-ok"
  if echo "$output" | grep -q "marker-hidden"; then false; fi
  if echo "$output" | grep -q "marker-backup"; then false; fi
  if echo "$output" | grep -q "marker-sub"; then false; fi
}

# RDC-REQ-F1482: 末尾に改行の無いファイルの次のファイルは、改行で区切られて別の行から始まる
@test "[RDC-REQ-F1482] ComposeRenderer: 末尾改行の無いファイルの次のファイルは別の行から始まる" {
  export RDC_WORKSPACE_PATH="$WS"
  mkdir -p "$WS/pre_build.d"
  printf 'RUN echo marker-a' > "$WS/pre_build.d/10-a"
  printf 'RUN echo marker-b\n' > "$WS/pre_build.d/20-b"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  echo "$output" | grep -qx "RUN echo marker-a"
  echo "$output" | grep -qx "RUN echo marker-b"
}

# RDC-REQ-F1482: 旧 pre_build.dockerfile / pre_build.deployment.dockerfile は認識されない
@test "[RDC-REQ-F1482] ComposeRenderer: 旧 pre_build.dockerfile・pre_build.deployment.dockerfile は挿入されない" {
  export RDC_WORKSPACE_PATH="$WS"
  echo "RUN echo marker-legacy" > "$WS/pre_build.dockerfile"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  if echo "$output" | grep -q "marker-legacy"; then false; fi
  export RDC_DEPLOYMENT_BUILD="true"
  echo "RUN echo marker-legacy-deploy" > "$WS/pre_build.deployment.dockerfile"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  if echo "$output" | grep -q "marker-legacy"; then false; fi
  unset RDC_DEPLOYMENT_BUILD
}

# RDC-REQ-F1483: post_build.d/ の内容は通常 build の bundle install の直後に挿入され、FROM 直後には挿入されない
@test "[RDC-REQ-F1483] ComposeRenderer: post_build.d/ の内容が bundle install の直後に挿入される" {
  export RDC_WORKSPACE_PATH="$WS"
  mkdir -p "$WS/post_build.d"
  echo "RUN echo marker-post-b" > "$WS/post_build.d/20-b"
  echo "RUN echo marker-post-a" > "$WS/post_build.d/10-a"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  local bundle_n a_n b_n cjk_n
  bundle_n=$(echo "$output" | grep -n 'bundle install$' | head -1 | cut -d: -f1)
  a_n=$(echo "$output" | grep -n "marker-post-a" | head -1 | cut -d: -f1)
  b_n=$(echo "$output" | grep -n "marker-post-b" | head -1 | cut -d: -f1)
  cjk_n=$(echo "$output" | grep -n "Install CJK fonts" | head -1 | cut -d: -f1)
  [ -n "$bundle_n" ]
  [ -n "$a_n" ]
  [ "$a_n" -gt "$bundle_n" ]
  [ "$a_n" -lt "$b_n" ]
  [ "$a_n" -gt "$cjk_n" ]
}

# RDC-REQ-F1483: deployment build でも bundle install --deployment の直後に挿入される
@test "[RDC-REQ-F1483] ComposeRenderer: deployment build でも post_build.d/ の内容が bundle install --deployment の直後に挿入される" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_DEPLOYMENT_BUILD="true"
  mkdir -p "$WS/post_build.d"
  echo "RUN echo marker-post-deploy" > "$WS/post_build.d/10-a"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  local bundle_n marker_n
  bundle_n=$(echo "$output" | grep -n 'bundle install --deployment$' | head -1 | cut -d: -f1)
  marker_n=$(echo "$output" | grep -n "marker-post-deploy" | head -1 | cut -d: -f1)
  [ -n "$bundle_n" ]
  [ -n "$marker_n" ]
  [ "$marker_n" -gt "$bundle_n" ]
  unset RDC_DEPLOYMENT_BUILD
}

# RDC-REQ-F1483: アセットプリコンパイルを行う場合、post_build.d/ の内容はプリコンパイルより前に置かれる
@test "[RDC-REQ-F1483] ComposeRenderer: post_build.d/ の内容はアセットプリコンパイルより前に置かれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/themes"
  mkdir -p "$WS/post_build.d"
  echo "RUN echo marker-post-order" > "$WS/post_build.d/10-a"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  local marker_n precompile_n
  marker_n=$(echo "$output" | grep -n "marker-post-order" | head -1 | cut -d: -f1)
  precompile_n=$(echo "$output" | grep -n "assets:precompile" | head -1 | cut -d: -f1)
  [ -n "$marker_n" ]
  [ -n "$precompile_n" ]
  [ "$marker_n" -lt "$precompile_n" ]
}

# RDC-REQ-F1483: post_build.d/ が存在しない・空の場合、出力は既存の内容と変わらない（回帰確認）
@test "[RDC-REQ-F1483] ComposeRenderer: post_build.d/ が存在しない・空の場合、bundle install 直後に追加の挿入が無い（回帰確認）" {
  export RDC_WORKSPACE_PATH="$WS"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  local baseline="$output"
  mkdir -p "$WS/post_build.d"
  run compose_renderer_render_dockerfile
  [ "$status" -eq 0 ]
  [ "$output" = "$baseline" ]
  local bundle_n next_line
  bundle_n=$(echo "$baseline" | grep -n 'bundle install$' | head -1 | cut -d: -f1)
  next_line=$(echo "$baseline" | sed -n "$((bundle_n + 1))p")
  [ -z "$next_line" ] || [[ "$next_line" == "LABEL "* ]] || [[ "$next_line" == "# Precompile"* ]]
}

# RDC-REQ-F0303H: テーマパスが /usr/src/redmine/themes のとき compose に build.args と secret_key_base が含まれる
@test "[RDC-REQ-F0303H] ComposeRenderer: themes=/usr/src/redmine/themes のとき compose に RAILS_RELATIVE_URL_ROOT args と secret_key_base が含まれる" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/themes"
  export RDC_RELATIVE_URL_ROOT=""
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "RAILS_RELATIVE_URL_ROOT"
  echo "$output" | grep -q "secret_key_base"
}

# RDC-REQ-F0303H: テーマパスが /usr/src/redmine/public/themes のとき compose に build.args と secrets が含まれない
@test "[RDC-REQ-F0303H] ComposeRenderer: themes=/usr/src/redmine/public/themes のとき compose に secret_key_base が含まれない" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_THEMES_CONTAINER_PATH="/usr/src/redmine/public/themes"
  export RDC_RELATIVE_URL_ROOT=""
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qv "secret_key_base"
}

# ---- docker_is_rootless() ----

# RDC-REQ-F1010: RDC_MOCK_DOCKER_ROOTLESS=true のとき rootless (成功) と判定する
@test "[RDC-REQ-F1010] docker_is_rootless: RDC_MOCK_DOCKER_ROOTLESS=true のとき成功(rootless)を返す" {
  RDC_MOCK_DOCKER_ROOTLESS=true run docker_is_rootless
  [ "$status" -eq 0 ]
}

# RDC-REQ-F1010: RDC_MOCK_DOCKER_ROOTLESS=false のとき rootful (失敗) と判定する
@test "[RDC-REQ-F1010] docker_is_rootless: RDC_MOCK_DOCKER_ROOTLESS=false のとき失敗(rootful)を返す" {
  RDC_MOCK_DOCKER_ROOTLESS=false run docker_is_rootless
  [ "$status" -eq 1 ]
}

# RDC-REQ-F1010: モック未指定・RDC_ALLOW_MOCK=1 のときは既存テストとの後方互換のため rootful (失敗) 扱いにする
@test "[RDC-REQ-F1010] docker_is_rootless: RDC_ALLOW_MOCK=1 かつ個別モック未指定のとき rootful (失敗) 扱いになる" {
  RDC_ALLOW_MOCK=1 run docker_is_rootless
  [ "$status" -eq 1 ]
}

# ---- _generate_service_port_reserved_by_sibling_workspace() / _generate_service_find_free_port() ----
# 設計: develop/docs/1B-DESIGN-F1441-status-accuracy-and-port-collision.md 4節

# RDC-REQ-F1441, F0998: 兄弟ワークスペースの .rdc_state が記録する redmine_bind のポートは予約済みとみなす
@test "[RDC-REQ-F1441][RDC-REQ-F0998] _generate_service_port_reserved_by_sibling_workspace: 兄弟の redmine_bind ポートと一致すれば予約済みと判定する" {
  local parent
  parent=$(mktemp -d)
  local ws_a="$parent/workspace-a"
  local ws_b="$parent/workspace-b"
  mkdir -p "$ws_a" "$ws_b"
  echo "redmine_bind=127.0.0.1:38080" > "$ws_a/.rdc_state"

  run _generate_service_port_reserved_by_sibling_workspace 38080 "$ws_b"
  [ "$status" -eq 0 ]
  rm -rf "$parent"
}

# RDC-REQ-F1441: 兄弟の redmine_bind と一致しないポートは予約済みと判定しない
@test "[RDC-REQ-F1441] _generate_service_port_reserved_by_sibling_workspace: 一致しないポートは予約済みと判定しない" {
  local parent
  parent=$(mktemp -d)
  local ws_a="$parent/workspace-a"
  local ws_b="$parent/workspace-b"
  mkdir -p "$ws_a" "$ws_b"
  echo "redmine_bind=127.0.0.1:38080" > "$ws_a/.rdc_state"

  run _generate_service_port_reserved_by_sibling_workspace 38081 "$ws_b"
  [ "$status" -ne 0 ]
  rm -rf "$parent"
}

# RDC-REQ-F1441: 自分自身のワークスペースは走査対象から除外する
@test "[RDC-REQ-F1441] _generate_service_port_reserved_by_sibling_workspace: 自分自身の .rdc_state は対象外" {
  local parent
  parent=$(mktemp -d)
  local ws_a="$parent/workspace-a"
  mkdir -p "$ws_a"
  echo "redmine_bind=127.0.0.1:38080" > "$ws_a/.rdc_state"

  run _generate_service_port_reserved_by_sibling_workspace 38080 "$ws_a"
  [ "$status" -ne 0 ]
  rm -rf "$parent"
}

# RDC-REQ-F1441: clean 済み（redmine_bind 未記録）の兄弟は予約済みとみなさない
@test "[RDC-REQ-F1441] _generate_service_port_reserved_by_sibling_workspace: clean済みの兄弟（redmine_bind未記録）は対象外" {
  local parent
  parent=$(mktemp -d)
  local ws_a="$parent/workspace-a"
  local ws_b="$parent/workspace-b"
  mkdir -p "$ws_a" "$ws_b"
  echo "clean_status=done" > "$ws_a/.rdc_state"

  run _generate_service_port_reserved_by_sibling_workspace 38080 "$ws_b"
  [ "$status" -ne 0 ]
  rm -rf "$parent"
}

# RDC-REQ-F1441, F0998: find_free_port は兄弟が予約済みのポートをスキップして次の空きポートを返す
@test "[RDC-REQ-F1441][RDC-REQ-F0998] _generate_service_find_free_port: 兄弟が予約済みのポートをスキップする" {
  local parent
  parent=$(mktemp -d)
  local ws_a="$parent/workspace-a"
  local ws_b="$parent/workspace-b"
  mkdir -p "$ws_a" "$ws_b"
  echo "redmine_bind=127.0.0.1:47800" > "$ws_a/.rdc_state"

  run _generate_service_find_free_port 47800 "$ws_b"
  [ "$status" -eq 0 ]
  [ "$output" != "47800" ]
  rm -rf "$parent"
}

# RDC-REQ-F1441: workspace_path 省略時（後方互換）は従来通り動作する
@test "[RDC-REQ-F1441] _generate_service_find_free_port: workspace_path省略時は兄弟チェックを行わない" {
  run _generate_service_find_free_port 47900
  [ "$status" -eq 0 ]
  [ "$output" = "47900" ]
}

# ---- RemovePluginService#run_reverse_migrate ----

# RDC-REQ-F1105 (RDC #210): 逆マイグレーションのrake呼び出しが、正しいタスク名（複数形
# redmine:plugins:migrate）と、VERSION=・NAME=・RAILS_ENV=を別々のargv要素として渡すこと。
# 既存のrdw_remove_plugin.batsはRDC_ALLOW_MOCKで本処理自体を無効化しているため検出できない
# （修正前は、タスク名と各引数が1個の文字列へ結合されて渡され、かつタスク名が存在しない単数形
# redmine:plugin:migrateになっているため、本テストはこの時点でRED想定）。
@test "[RDC-REQ-F1105] RemovePluginService: 逆マイグレーションのrake呼び出しに正しいタスク名・argv分割で渡す" {
  local fake_dir log_file
  fake_dir=$(mktemp -d)
  log_file="$fake_dir/docker.log"
  cat > "$fake_dir/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" >> "$FAKE_DOCKER_LOG"
exit 0
EOF
  chmod +x "$fake_dir/docker"
  export FAKE_DOCKER_LOG="$log_file"
  export PATH="$fake_dir:$PATH"
  unset RDC_ALLOW_MOCK
  unset RDC_MOCK_REVERSE_MIGRATE_FAIL

  run remove_plugin_service_run_reverse_migrate "$WS" "my_plugin"
  [ "$status" -eq 0 ]

  local lines=()
  mapfile -t lines < "$log_file"
  [ "${#lines[@]}" -eq 11 ]
  [ "${lines[6]}" = "rake" ]
  [ "${lines[7]}" = "redmine:plugins:migrate" ]
  [ "${lines[8]}" = "VERSION=0" ]
  [ "${lines[9]}" = "NAME=my_plugin" ]
  [ "${lines[10]}" = "RAILS_ENV=production" ]
}

# ---- InfoService#get_runtime_state: 実Docker呼び出し経路 (RDC-REQ-F1460, RDC #232) ----

# rdw_info_runtime_stub_fake_docker()
# info_service_get_runtime_state()の実Docker呼び出し経路（RDC_MOCK_REDMINE_RUNNING等の
# 早期return分岐を使わない経路）を検証するため、PATH上にfake dockerを配置する。
# `docker ps`はargv中の`com.docker.compose.service=<name>`から対象サービス名を読み取り、
# running_servicesに含まれる場合のみコンテナIDを1行返す。`docker inspect`はstarted_atを返す。
# 既存のサービス単位ショートカットmock（RDC_MOCK_*_RUNNING等）は無効化し、実経路を通す。
# args: running_services（スペース区切り。例: "db", "redmine"）, started_at（省略可）
# 呼び出し元のシェル変数 RDW_FAKE_DOCKER_DIR に作成したfake_dirのパスを設定する（teardown時の
# rm -rf用）。env変更をコマンド置換のサブシェルへ逃がさないため、$(...)経由では呼び出さないこと。
rdw_info_runtime_stub_fake_docker() {
  local running_services="${1:?running_services required}"
  local started_at="${2:-}"
  RDW_FAKE_DOCKER_DIR=$(mktemp -d)
  local fake_dir="$RDW_FAKE_DOCKER_DIR"
  cat > "$fake_dir/docker" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [[ "\${1:-}" == "ps" ]]; then
  service=""
  for arg in "\$@"; do
    case "\$arg" in
      label=com.docker.compose.service=*) service="\${arg#label=com.docker.compose.service=}" ;;
    esac
  done
  for running in ${running_services}; do
    if [[ "\$running" == "\$service" ]]; then
      echo "fake-container-\$service"
      exit 0
    fi
  done
  exit 0
elif [[ "\${1:-}" == "inspect" ]]; then
  echo "${started_at}"
  exit 0
fi
exit 0
EOF
  chmod +x "$fake_dir/docker"
  export PATH="$fake_dir:$PATH"
  export RDC_MOCK_DOCKER_DAEMON_REACHABLE=true
  unset RDC_MOCK_REDMINE_RUNNING RDC_MOCK_DB_RUNNING RDC_MOCK_COMPOSE_RUNNING \
        RDC_MOCK_CONTAINER_STARTED_AT RDC_MOCK_DB_CONTAINER_STARTED_AT
}

# RDC-REQ-F1460 (RDC #232): redmineサービスが停止中でも、dbサービスのコンテナが稼働中で
# あればrunningと判定される（redmine専用ゲートにdbの判定が従属しないこと）。
# 既存のrdw_info.batsはRDC_MOCK_DB_CONTAINER_STARTED_AT等で本関数のcase文冒頭から早期
# returnするため、実際のdocker ps呼び出し経路（ゲート含む）を検出できない
# （修正前は、ゲートがredmineサービス専用で、redmine停止中はdbの実際の状態を見ずにstoppedを
# 返すため、本テストはこの時点でRED想定）。
@test "[RDC-REQ-F1460] info_service_get_runtime_state: redmine停止・db稼働という非対称な実Docker状態をredmine専用ゲートに従属せず判定する" {
  touch "$WS/docker-compose.yml"
  rdw_info_runtime_stub_fake_docker "db" "2026-08-17T02:05:09Z"

  run info_service_get_runtime_state "$WS" "db"
  [ "$status" -eq 0 ]
  local lines=()
  mapfile -t lines <<< "$output"
  [ "${lines[0]}" = "running" ]
  [ "${lines[1]}" = "2026-08-17T02:05:09Z" ]
  rm -rf "$RDW_FAKE_DOCKER_DIR"
}

# RDC-REQ-F1460 (RDC #232): redmineサービスが稼働中でゲートを通過しても、db固有のコンテナが
# 見つからない場合はstoppedと判定される（container_id空時のフォールスルー無し）
# （修正前は、ゲート通過後にcontainer_idが空でも無条件でrunningを返すため、本テストはこの
# 時点でRED想定）。
@test "[RDC-REQ-F1460] info_service_get_runtime_state: ゲートは通過するがdb固有のコンテナが見つからない場合はstoppedと判定する" {
  touch "$WS/docker-compose.yml"
  rdw_info_runtime_stub_fake_docker "redmine"

  run info_service_get_runtime_state "$WS" "db"
  [ "$status" -eq 0 ]
  local lines=()
  mapfile -t lines <<< "$output"
  [ "${lines[0]}" = "stopped" ]
  rm -rf "$RDW_FAKE_DOCKER_DIR"
}

# RDC-REQ-F1404 (RDC #232回帰確認): redmine自身の稼働判定も、ゲート廃止後の対象サービス
# 固有のdocker ps問い合わせのみで引き続き正しく行える
@test "[RDC-REQ-F1404] info_service_get_runtime_state: ゲート廃止後もredmine自身の稼働判定は実Docker呼び出し経路で正しく行われる" {
  touch "$WS/docker-compose.yml"
  rdw_info_runtime_stub_fake_docker "redmine" "2026-08-17T02:05:09Z"

  run info_service_get_runtime_state "$WS" "redmine"
  [ "$status" -eq 0 ]
  local lines=()
  mapfile -t lines <<< "$output"
  [ "${lines[0]}" = "running" ]
  [ "${lines[1]}" = "2026-08-17T02:05:09Z" ]
  rm -rf "$RDW_FAKE_DOCKER_DIR"

  rdw_info_runtime_stub_fake_docker "db"
  run info_service_get_runtime_state "$WS" "redmine"
  [ "$status" -eq 0 ]
  mapfile -t lines <<< "$output"
  [ "${lines[0]}" = "stopped" ]
  rm -rf "$RDW_FAKE_DOCKER_DIR"
}

# ---- status_service_json_escape (RDC-REQ-F1401 / RDC-REQ-F0973) ----

@test "[RDC-REQ-F1401] status_service_json_escape: 通常の文字列は変更しない" {
  run status_service_json_escape "https://example.com/p.git"
  [ "$status" -eq 0 ]
  [ "$output" = "https://example.com/p.git" ]
}

@test "[RDC-REQ-F1401] status_service_json_escape: 空文字列は空文字列を返す" {
  run status_service_json_escape ""
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "[RDC-REQ-F1401] status_service_json_escape: 二重引用符をエスケープする" {
  run status_service_json_escape 'a"b'
  [ "$status" -eq 0 ]
  [ "$output" = 'a\"b' ]
}

@test "[RDC-REQ-F1401] status_service_json_escape: バックスラッシュを先に置換し二重にエスケープしない" {
  run status_service_json_escape 'a\"b'
  [ "$status" -eq 0 ]
  [ "$output" = 'a\\\"b' ]
}

@test "[RDC-REQ-F1401] status_service_json_escape: 改行・復帰・タブをエスケープする" {
  run status_service_json_escape $'a\nb\rc\td'
  [ "$status" -eq 0 ]
  [ "$output" = 'a\nb\rc\td' ]
}

# ---- compose_renderer_postgres_data_mount (RDC-REQ-F1499) ----

# RDC-REQ-F1499: メジャーバージョン17以下は /var/lib/postgresql/data
@test "[RDC-REQ-F1499] compose_renderer_postgres_data_mount: 17以下は /var/lib/postgresql/data を返す" {
  local img
  for img in postgres:9 postgres:14-alpine postgres:17 postgres:17.5 postgres:17-alpine; do
    run compose_renderer_postgres_data_mount "$img"
    [ "$status" -eq 0 ] || { echo "failed: $img"; false; }
    [ "$output" = "/var/lib/postgresql/data" ] || { echo "wrong: $img -> $output"; false; }
  done
}

# RDC-REQ-F1499: メジャーバージョン18以上は /var/lib/postgresql
@test "[RDC-REQ-F1499] compose_renderer_postgres_data_mount: 18以上は /var/lib/postgresql を返す" {
  local img
  for img in postgres:18 postgres:18-alpine postgres:18.1-trixie postgres:19 postgres:100-alpine; do
    run compose_renderer_postgres_data_mount "$img"
    [ "$status" -eq 0 ] || { echo "failed: $img"; false; }
    [ "$output" = "/var/lib/postgresql" ] || { echo "wrong: $img -> $output"; false; }
  done
}

# RDC-REQ-F1499: 先頭の 0 は10進数として扱う（08 は 8、018 は 18）
@test "[RDC-REQ-F1499] compose_renderer_postgres_data_mount: 先頭が 0 の数字を10進数として扱う" {
  run compose_renderer_postgres_data_mount "postgres:08"
  [ "$status" -eq 0 ]
  [ "$output" = "/var/lib/postgresql/data" ]
  run compose_renderer_postgres_data_mount "postgres:018"
  [ "$status" -eq 0 ]
  [ "$output" = "/var/lib/postgresql" ]
}

# RDC-REQ-F1499: タグの先頭が数字でない場合は失敗する
@test "[RDC-REQ-F1499] compose_renderer_postgres_data_mount: タグの先頭が数字でない場合は失敗する" {
  run compose_renderer_postgres_data_mount "postgres:17"
  [ "$status" -eq 0 ]
  local img
  for img in postgres:latest postgres:alpine postgres:bookworm postgres: ""; do
    run compose_renderer_postgres_data_mount "$img"
    [ "$status" -ne 0 ] || { echo "accepted: '$img'"; false; }
  done
}

# RDC-REQ-F1499: ComposeRenderer は RDC_POSTGRES_IMAGE のメジャーバージョンに合わせて db_data のマウント先を描画する
@test "[RDC-REQ-F1499] ComposeRenderer: RDC_POSTGRES_IMAGE のメジャーバージョンに応じて db_data のマウント先を描画する" {
  export RDC_WORKSPACE_PATH="$WS"
  export RDC_POSTGRES_IMAGE="postgres:18-alpine"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qxF '      - db_data:/var/lib/postgresql'
  export RDC_POSTGRES_IMAGE="postgres:17-alpine"
  run compose_renderer_render_compose
  [ "$status" -eq 0 ]
  echo "$output" | grep -qxF '      - db_data:/var/lib/postgresql/data'
}

# ---- generate_service_recorded_postgres_image (RDC-REQ-F1501・RDC-REQ-F1505) ----

# RDC-REQ-F1505: 記録がある場合はその値
@test "[RDC-REQ-F1505] generate_service_recorded_postgres_image: 記録がある場合は記録値を返す" {
  export RDC_STATE_postgres_image_tag="postgres:16-alpine"
  export RDC_STATE_generate_status="done"
  run generate_service_recorded_postgres_image
  [ "$status" -eq 0 ]
  [ "$output" = "postgres:16-alpine" ]
}

# RDC-REQ-F1505: 記録が無く generate 済みなら postgres:14-alpine
@test "[RDC-REQ-F1505] generate_service_recorded_postgres_image: 記録が無く generate 済みなら postgres:14-alpine とみなす" {
  unset RDC_STATE_postgres_image_tag
  export RDC_STATE_generate_status="done"
  run generate_service_recorded_postgres_image
  [ "$status" -eq 0 ]
  [ "$output" = "postgres:14-alpine" ]
}

# RDC-REQ-F1505: 記録が無く generate 未実施なら空
@test "[RDC-REQ-F1505] generate_service_recorded_postgres_image: 記録が無く generate 未実施なら空を返す" {
  unset RDC_STATE_postgres_image_tag
  export RDC_STATE_generate_status="pending"
  run generate_service_recorded_postgres_image
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ---- upgrade_db_service_tag_from_dump_name (RDC-REQ-F1510) ----

# RDC-REQ-F1510: ファイル名の末尾の日時を除いた部分をタグとして取り出す
@test "[RDC-REQ-F1510] upgrade_db_service_tag_from_dump_name: 末尾の日時を除いたタグを取り出す" {
  source lib/rdc/upgrade_db_service.bash
  run upgrade_db_service_tag_from_dump_name "upgrade_db_from_17-alpine_20260101-000000.dump"
  [ "$status" -eq 0 ]
  [ "$output" = "17-alpine" ]
  run upgrade_db_service_tag_from_dump_name "upgrade_db_from_17_beta-1.2_20261231-235959.dump"
  [ "$status" -eq 0 ]
  [ "$output" = "17_beta-1.2" ]
}

# RDC-REQ-F1510: 書式に一致しない、またはタグが不正な場合は失敗する
@test "[RDC-REQ-F1510] upgrade_db_service_tag_from_dump_name: 書式に一致しない・タグが不正な場合は失敗する" {
  source lib/rdc/upgrade_db_service.bash
  run upgrade_db_service_tag_from_dump_name "upgrade_db_from_17-alpine_20260101-000000.dump"
  [ "$status" -eq 0 ]
  local name
  for name in "dbdump_redmine_6.1.2_20260101-000000.dump" "upgrade_db_from_17-alpine.dump" \
              "upgrade_db_from__20260101-000000.dump" "upgrade_db_from_latest_20260101-000000.dump" \
              "upgrade_db_from_a:b_20260101-000000.dump" "upgrade_db_from_17-alpine_2026-000000.dump" \
              "upgrade_db_from_17-alpine_20260101-000000.dump.bak" ""; do
    run upgrade_db_service_tag_from_dump_name "$name"
    [ "$status" -ne 0 ] || { echo "accepted: '$name'"; false; }
  done
}

# ---- dump のリストア失敗（PostgreSQLのバージョン不一致）時の案内 (RDC-REQ-F1502) ----

# pg_restore がバージョン不一致で失敗し、psql へのフォールバックも失敗する fake docker を PATH へ置く
_rdw_unit_fake_docker_version_mismatch() {
  RDW_FAKE_DOCKER_DIR=$(mktemp -d)
  cat > "$RDW_FAKE_DOCKER_DIR/docker" <<'EOS'
#!/usr/bin/env bash
case "$*" in
  *"pg_restore --version"*) echo "pg_restore (PostgreSQL) 14.23" ;;
  *"pg_restore --no-owner"*) echo "pg_restore: error: unsupported version (1.16) in file header" >&2; exit 1 ;;
  *pg_isready*) exit 0 ;;
  *psql*) cat > /dev/null; echo "psql: error: syntax error" >&2; exit 1 ;;
  *) exit 0 ;;
esac
EOS
  chmod +x "$RDW_FAKE_DOCKER_DIR/docker"
  export PATH="$RDW_FAKE_DOCKER_DIR:$PATH"
  unset RDC_ALLOW_MOCK RPDT_ALLOW_MOCK
  touch "$WS/docker-compose.yml"
  echo "dummy" > "$WS/newer.dump"
}

# RDC-REQ-F1502: prepare-db 向けの案内は、基本ルートである upgrade-db だけを案内する
@test "[RDC-REQ-F1502] prepare_db_service_restore_dump: バージョン不一致の案内は upgrade-db を案内し、compose の手動編集や generate の再実行を案内しない" {
  _rdw_unit_fake_docker_version_mismatch
  run prepare_db_service_restore_dump "$WS/newer.dump" "$WS"
  rm -rf "$RDW_FAKE_DOCKER_DIR"
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "pg_restore version mismatch"
  echo "$output" | grep -q "upgrade-db --postgres-tag"
  ! echo "$output" | grep -q "re-run generate"
  ! echo "$output" | grep -q "docker-compose.yml to a newer"
  ! echo "$output" | grep -q "pg_dump from the same PG version"
}

# RDC-REQ-F1502: upgrade-db から呼ぶ場合は、upgrade-db の案内を出さない（復旧方法は upgrade-db が別に案内する）
@test "[RDC-REQ-F1502] prepare_db_service_restore_dump: upgrade-db から呼ぶ場合は upgrade-db の案内と Solution を出さない" {
  _rdw_unit_fake_docker_version_mismatch
  run prepare_db_service_restore_dump "$WS/newer.dump" "$WS" "upgrade-db"
  rm -rf "$RDW_FAKE_DOCKER_DIR"
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "pg_restore version mismatch"
  ! echo "$output" | grep -q "upgrade-db --postgres-tag"
  ! echo "$output" | grep -q "Solution"
  ! echo "$output" | grep -q "re-run generate"
}
