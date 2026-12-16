#!/usr/bin/env bash
# lib/rdc/info_service.bash
# ワークスペース基本情報を機械可読（JSON）/ 人間可読形式で出力する Service（読み取り専用）
# 根拠要件: RDC-REQ-F1401〜RDC-REQ-F1409, RDC-REQ-F1410〜RDC-REQ-F1411, RDC-REQ-F0972〜RDC-REQ-F0979

_RDC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_RDC_LIB_DIR/state_store.bash"
source "$_RDC_LIB_DIR/logger.bash"
source "$_RDC_LIB_DIR/status_service.bash"

# info_service_run()
# info サブコマンド全体を実行する（読み取り専用：.rdc_state を変更しない）
# Docker 操作は不要。稼働状態取得のみベストエフォート（RDC-REQ-F0001 の対象外）。
# args: argv...
# returns: exit_code
info_service_run() {
  local json_mode=false

  for arg in "$@"; do
    case "$arg" in
      --json) json_mode=true ;;
      --help|-h)
        info_service_show_usage
        return 0
        ;;
    esac
  done

  local workspace
  workspace=$(state_store_find_workspace_root) || {
    info_service_emit_not_initialized_error "$json_mode"
    return 1
  }
  export RDC_LOG_FILE="$workspace/redmine-docker-workspace.log"

  if [[ ! -f "$workspace/.rdc_state" ]]; then
    info_service_emit_not_initialized_error "$json_mode"
    return 1
  fi

  state_store_load "$workspace"

  if [[ "${RDC_STATE_clean_status:-}" == "done" ]]; then
    info_service_emit_not_initialized_error "$json_mode"
    return 1
  fi

  info_service_collect_fields "$workspace"

  if [[ "$json_mode" == true ]]; then
    info_service_render_json
  else
    info_service_render_human
  fi
  return 0
}

# info_service_show_usage()
# info の Usage を表示する (RDC-REQ-F1408, F1409)
info_service_show_usage() {
  echo "Usage: redmine-docker-workspace info [--json]"
  echo ""
  echo "Display read-only workspace information: product/image, bind address,"
  echo "relative_url_root, pipeline step status, verification summary, and"
  echo "container runtime state. Unlike status, info does not require Docker"
  echo "(runtime state is best-effort and falls back to 'unknown')."
  echo ""
  echo "Options:"
  echo "  --json      Output the same information as JSON to stdout"
  echo "  -h, --help  Show this help"
}

# info_service_emit_not_initialized_error()
# .rdc_state が存在しない/クリーン済みの場合のエラーを出力する (RDC-REQ-F1405, F1411)
# args: json_mode (true/false)
info_service_emit_not_initialized_error() {
  local json_mode="${1:-false}"
  if [[ "$json_mode" == "true" ]]; then
    cat <<'EOF'
{
  "error": "workspace_not_initialized",
  "message": "Workspace not initialized. Run 'init' to start."
}
EOF
  else
    echo "ERROR: Workspace not initialized. Run 'init' to start." >&2
  fi
}

# info_service_collect_fields()
# 表示に必要な各フィールドを INFO_* グローバル変数へ集約する
# args: workspace_path
info_service_collect_fields() {
  local workspace_path="${1:?workspace_path required}"

  INFO_WORKSPACE_PATH="$workspace_path"
  INFO_MODE="${RDC_STATE_mode:-}"
  INFO_PRODUCT="${RDC_STATE_product:-}"
  INFO_TAG="${RDC_STATE_target_image_tag:-}"
  INFO_BASE_IMAGE_TAG="${RDC_STATE_base_image_tag:-}"
  INFO_BIND="${RDC_STATE_redmine_bind:-127.0.0.1:38080}"
  INFO_RELATIVE_URL_ROOT="${RDC_STATE_relative_url_root:-}"

  # RDC-REQ-F1414: redmine_version が未保存（Passengerモード・本機能実装前に generate 済みの
  # ワークスペース・検出失敗時）は target_image_tag へフォールバックする
  INFO_REDMINE_VERSION="${RDC_STATE_redmine_version:-}"
  if [[ -z "$INFO_REDMINE_VERSION" || "$INFO_REDMINE_VERSION" == "unknown" ]]; then
    INFO_REDMINE_VERSION="$INFO_TAG"
  fi

  INFO_STEP_INIT="${RDC_STATE_init_status:-pending}"
  INFO_STEP_GENERATE="${RDC_STATE_generate_status:-pending}"
  INFO_STEP_PREPARE_DB="${RDC_STATE_import_status:-pending}"
  INFO_STEP_MIGRATE="${RDC_STATE_migrate_status:-pending}"
  INFO_STEP_CHECK="${RDC_STATE_check_status:-pending}"

  if [[ -f "$workspace_path/docker-compose.yml" ]]; then
    INFO_IMAGE="$(status_service_get_target_image_name "$workspace_path")"
  else
    INFO_IMAGE=""
  fi

  INFO_VERIFICATION_STATUS=""
  INFO_VERIFICATION_TIMESTAMP=""
  INFO_VERIFICATION_BASE_IMAGE_DIGEST=""
  if [[ "$INFO_STEP_CHECK" == "done" ]]; then
    info_service_load_manifest_summary "$workspace_path"
  fi

  local runtime_lines
  mapfile -t runtime_lines < <(info_service_get_runtime_state "$workspace_path" "redmine")
  INFO_RUNTIME_STATE="${runtime_lines[0]:-unknown}"
  INFO_RUNTIME_STARTED_AT="${runtime_lines[1]:-}"

  # RDC-REQ-F1458: ruby_version が未保存・unknownの場合も unknown として明示する
  INFO_RUBY_VERSION="${RDC_STATE_ruby_version:-unknown}"

  # RDC-REQ-F1459: plugins/配下の一覧（TSV: name\tgit_url\tref）をそのまま保持する
  INFO_PLUGINS=$(status_service_collect_plugins "$workspace_path")

  # RDC-REQ-F1460: dbサービスコンテナ単体の稼働状態（redmineとは独立にベストエフォート取得）
  local db_runtime_lines
  mapfile -t db_runtime_lines < <(info_service_get_runtime_state "$workspace_path" "db")
  INFO_DB_RUNTIME_STATE="${db_runtime_lines[0]:-unknown}"
  INFO_DB_RUNTIME_STARTED_AT="${db_runtime_lines[1]:-}"

  # RDC-REQ-F1461: DB接続情報はcompose_renderer.bash/dbdump_service.bashが固定生成する値と
  # 同じものを返す。generate未完了（docker-compose.yml不在）時は接続先が存在しないため省略する。
  INFO_DB_CONNECTION_AVAILABLE=false
  if [[ -f "$workspace_path/docker-compose.yml" ]]; then
    INFO_DB_CONNECTION_AVAILABLE=true
    INFO_DB_HOST="db"
    INFO_DB_PORT="5432"
    INFO_DB_PUBLISHED_PORT="${RDC_STATE_postgres_publish_port:-}"
  fi
}

# info_service_load_manifest_summary()
# verification/manifest.json から検証日時・base_image_digest・status を読み取る (RDC-REQ-F1403)
# args: workspace_path
info_service_load_manifest_summary() {
  local workspace_path="${1:?workspace_path required}"
  local manifest_file="$workspace_path/verification/manifest.json"
  [[ -f "$manifest_file" ]] || return 0

  # grep が対象キー不一致で exit 1 を返しても、bin/redmine-docker-workspace の
  # set -euo pipefail によりコマンド全体が異常終了しないよう、各抽出は `|| true` で保護する。
  INFO_VERIFICATION_STATUS=$( (grep -o '"status"[[:space:]]*:[[:space:]]*"[^"]*"' "$manifest_file" || true) | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/')
  INFO_VERIFICATION_TIMESTAMP=$( (grep -o '"timestamp"[[:space:]]*:[[:space:]]*"[^"]*"' "$manifest_file" || true) | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/')
  INFO_VERIFICATION_BASE_IMAGE_DIGEST=$( (grep -o '"base_image_digest"[[:space:]]*:[[:space:]]*"[^"]*"' "$manifest_file" || true) | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/')
}

# info_service_get_runtime_state()
# 指定サービス（redmine|db）のコンテナ単体の稼働状態・起動日時をベストエフォートで取得する
# (RDC-REQ-F1404, RDC-REQ-F1460)
# args: workspace_path, service_name (redmine|db)
# stdout: 1行目 state(running/stopped/unknown), 2行目 started_at（running時のみ）
# returns: 0 always
info_service_get_runtime_state() {
  local workspace_path="${1:?workspace_path required}"
  local service_name="${2:?service_name required}"

  case "$service_name" in
    redmine)
      if [[ -n "${RDC_MOCK_CONTAINER_STARTED_AT:-}" ]]; then
        echo "running"
        echo "${RDC_MOCK_CONTAINER_STARTED_AT}"
        return 0
      fi
      if [[ -n "${RDC_MOCK_REDMINE_RUNNING:-}" ]]; then
        if [[ "${RDC_MOCK_REDMINE_RUNNING}" == "true" ]]; then
          echo "running"
          echo ""
        else
          echo "stopped"
        fi
        return 0
      fi
      ;;
    db)
      if [[ -n "${RDC_MOCK_DB_CONTAINER_STARTED_AT:-}" ]]; then
        echo "running"
        echo "${RDC_MOCK_DB_CONTAINER_STARTED_AT}"
        return 0
      fi
      if [[ -n "${RDC_MOCK_DB_RUNNING:-}" ]]; then
        if [[ "${RDC_MOCK_DB_RUNNING}" == "true" ]]; then
          echo "running"
          echo ""
        else
          echo "stopped"
        fi
        return 0
      fi
      ;;
  esac
  if [[ -n "${RDC_MOCK_COMPOSE_RUNNING:-}" ]]; then
    if [[ "${RDC_MOCK_COMPOSE_RUNNING}" == "true" ]]; then
      echo "running"
      echo ""
    else
      echo "stopped"
    fi
    return 0
  fi

  if ! status_service_check_docker_daemon_reachable; then
    echo "unknown"
    return 0
  fi

  local project_name container_id started_at
  project_name="$(basename "$workspace_path")"
  container_id=$(cd "$workspace_path" && docker ps \
    --filter "label=com.docker.compose.project=${project_name}" \
    --filter "label=com.docker.compose.service=${service_name}" \
    --filter "status=running" \
    --format '{{.ID}}' 2>/dev/null | head -1)
  if [[ -z "$container_id" ]]; then
    echo "stopped"
    return 0
  fi
  started_at=$(docker inspect --format '{{.State.StartedAt}}' "$container_id" 2>/dev/null || true)
  echo "running"
  echo "$started_at"
}

# info_service_render_human()
# 集約済み INFO_* 変数を人間可読形式で標準出力へ出力する
info_service_render_human() {
  echo "=== Workspace Info ==="
  echo "workspace:  ${INFO_WORKSPACE_PATH}"
  echo "mode:       ${INFO_MODE}"
  if [[ -n "$INFO_PRODUCT" ]]; then
    echo "product:    ${INFO_PRODUCT}"
  fi
  if [[ -n "$INFO_BASE_IMAGE_TAG" ]]; then
    echo "base_image: ${INFO_BASE_IMAGE_TAG}"
  fi
  echo "version:    ${INFO_REDMINE_VERSION}"
  echo "ruby:       ${INFO_RUBY_VERSION}"
  if [[ -n "$INFO_IMAGE" ]]; then
    echo "image:      ${INFO_IMAGE}"
  else
    echo "image:      (not generated yet)"
  fi
  echo "bind:       http://${INFO_BIND}${INFO_RELATIVE_URL_ROOT}/"
  echo ""
  echo "Steps:"
  printf "  %-12s %s\n" "init"       "$INFO_STEP_INIT"
  printf "  %-12s %s\n" "generate"   "$INFO_STEP_GENERATE"
  printf "  %-12s %s\n" "prepare-db" "$INFO_STEP_PREPARE_DB"
  printf "  %-12s %s\n" "migrate"    "$INFO_STEP_MIGRATE"
  printf "  %-12s %s\n" "check"      "$INFO_STEP_CHECK"
  echo ""
  # RDC-REQ-F1459: status の既存表示と完全に同一の書式にする
  local plugin_count=0
  echo "Plugins:"
  while IFS=$'\x1f' read -r plugin_name git_url ref version; do
    [[ -z "$plugin_name" ]] && continue
    plugin_count=$((plugin_count + 1))
    status_service_render_plugin_line "$plugin_name" "$git_url" "$ref" "$version"
  done <<< "$INFO_PLUGINS"
  if [[ "$plugin_count" -eq 0 ]]; then
    echo "  (no plugins installed)"
  fi
  echo ""
  echo "Verification:"
  if [[ "$INFO_STEP_CHECK" == "done" ]]; then
    echo "  status:             ${INFO_VERIFICATION_STATUS}"
    echo "  verified_at:        ${INFO_VERIFICATION_TIMESTAMP}"
    echo "  base_image_digest:  ${INFO_VERIFICATION_BASE_IMAGE_DIGEST}"
  else
    echo "  (check not completed)"
  fi
  echo ""
  echo "Runtime:"
  echo "  state:        ${INFO_RUNTIME_STATE}"
  if [[ "$INFO_RUNTIME_STATE" == "running" && -n "$INFO_RUNTIME_STARTED_AT" ]]; then
    echo "  started_at:   ${INFO_RUNTIME_STARTED_AT}"
  fi
  echo "  db_state:        ${INFO_DB_RUNTIME_STATE}"
  if [[ "$INFO_DB_RUNTIME_STATE" == "running" && -n "$INFO_DB_RUNTIME_STARTED_AT" ]]; then
    echo "  db_started_at:   ${INFO_DB_RUNTIME_STARTED_AT}"
  fi

  if [[ "$INFO_DB_CONNECTION_AVAILABLE" == "true" ]]; then
    echo ""
    echo "Database:"
    echo "  host:            ${INFO_DB_HOST}"
    echo "  port:            ${INFO_DB_PORT}"
    if [[ -n "$INFO_DB_PUBLISHED_PORT" ]]; then
      echo "  published_port:  ${INFO_DB_PUBLISHED_PORT}"
    fi
  fi
}

# info_service_render_json()
# 集約済み INFO_* 変数を JSON 形式で標準出力へ出力する (jq 不使用、文字列連結)
info_service_render_json() {
  local image_json="null"
  [[ -n "$INFO_IMAGE" ]] && image_json="\"$(status_service_json_escape "$INFO_IMAGE")\""

  local verification_json
  if [[ "$INFO_STEP_CHECK" == "done" ]]; then
    verification_json="    \"status\": \"$(status_service_json_escape "$INFO_VERIFICATION_STATUS")\",
    \"verified_at\": \"$(status_service_json_escape "$INFO_VERIFICATION_TIMESTAMP")\",
    \"base_image_digest\": \"$(status_service_json_escape "$INFO_VERIFICATION_BASE_IMAGE_DIGEST")\""
  else
    verification_json="    \"status\": \"not_completed\""
  fi

  local runtime_json
  if [[ "$INFO_RUNTIME_STATE" == "running" ]]; then
    runtime_json="    \"state\": \"running\",
    \"started_at\": \"$(status_service_json_escape "$INFO_RUNTIME_STARTED_AT")\""
  else
    runtime_json="    \"state\": \"$(status_service_json_escape "$INFO_RUNTIME_STATE")\""
  fi

  local db_runtime_json
  if [[ "$INFO_DB_RUNTIME_STATE" == "running" ]]; then
    db_runtime_json="      \"state\": \"running\",
      \"started_at\": \"$(status_service_json_escape "$INFO_DB_RUNTIME_STARTED_AT")\""
  else
    db_runtime_json="      \"state\": \"$(status_service_json_escape "$INFO_DB_RUNTIME_STATE")\""
  fi

  # RDC-REQ-F1459: プラグイン一覧をJSON配列として組み立てる（追跡情報なしはsource/refともにnull）
  local plugins_json=""
  local plugin_name git_url ref version plugin_entry
  while IFS=$'\x1f' read -r plugin_name git_url ref version; do
    [[ -z "$plugin_name" ]] && continue
    local source_json="null" ref_json="null" version_json="null"
    [[ -n "$git_url" ]] && source_json="\"$(status_service_json_escape "$git_url")\""
    [[ -n "$ref" ]] && ref_json="\"$(status_service_json_escape "$ref")\""
    # RDC-REQ-F1481, RDC-REQ-F1401: 値は " や \ を含み得る（gitのタグ名・ユーザー入力のref等）ため
    # status_service_json_escape でエスケープして埋め込む
    [[ -n "$version" ]] && version_json="\"$(status_service_json_escape "$version")\""
    plugin_entry="    {\"name\": \"$(status_service_json_escape "$plugin_name")\", \"source\": ${source_json}, \"ref\": ${ref_json}, \"version\": ${version_json}}"
    if [[ -z "$plugins_json" ]]; then
      plugins_json="$plugin_entry"
    else
      plugins_json="${plugins_json},
${plugin_entry}"
    fi
  done <<< "$INFO_PLUGINS"

  local plugins_array
  if [[ -z "$plugins_json" ]]; then
    plugins_array="[]"
  else
    plugins_array="[
${plugins_json}
  ]"
  fi

  local db_connection_json=""
  if [[ "$INFO_DB_CONNECTION_AVAILABLE" == "true" ]]; then
    local published_port_line=""
    if [[ -n "$INFO_DB_PUBLISHED_PORT" ]]; then
      published_port_line=",
    \"published_port\": ${INFO_DB_PUBLISHED_PORT}"
    fi
    # RDC-REQ-F1461: データベース名・ユーザー名は、ポート公開時の総当たり・辞書攻撃の
    # 手がかりとなるため含めない（00C21-REQUIREMENTS-CHANGE-db-connection-info-minimize.md）。
    db_connection_json=",
  \"db_connection\": {
    \"host\": \"$(status_service_json_escape "$INFO_DB_HOST")\",
    \"port\": ${INFO_DB_PORT}${published_port_line}
  }"
  fi

  cat <<EOF
{
  "workspace_path": "$(status_service_json_escape "$INFO_WORKSPACE_PATH")",
  "mode": "$(status_service_json_escape "$INFO_MODE")",
  "product": "$(status_service_json_escape "$INFO_PRODUCT")",
  "base_image_tag": "$(status_service_json_escape "$INFO_BASE_IMAGE_TAG")",
  "redmine_version": "$(status_service_json_escape "$INFO_REDMINE_VERSION")",
  "ruby_version": "$(status_service_json_escape "$INFO_RUBY_VERSION")",
  "image": ${image_json},
  "redmine_bind": "$(status_service_json_escape "$INFO_BIND")",
  "relative_url_root": "$(status_service_json_escape "$INFO_RELATIVE_URL_ROOT")",
  "steps": {
    "init": "$(status_service_json_escape "$INFO_STEP_INIT")",
    "generate": "$(status_service_json_escape "$INFO_STEP_GENERATE")",
    "prepare-db": "$(status_service_json_escape "$INFO_STEP_PREPARE_DB")",
    "migrate": "$(status_service_json_escape "$INFO_STEP_MIGRATE")",
    "check": "$(status_service_json_escape "$INFO_STEP_CHECK")"
  },
  "plugins": ${plugins_array},
  "verification": {
${verification_json}
  },
  "runtime": {
${runtime_json},
    "db": {
${db_runtime_json}
    }
  }${db_connection_json}
}
EOF
}
