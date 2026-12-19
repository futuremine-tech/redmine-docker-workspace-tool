#!/usr/bin/env bash
# lib/rdc/regenerate_service.bash
# 保存済みの generate 設定を変更せず Dockerfile のみを再生成する Service
# 根拠要件: RDC-REQ-F1488〜RDC-REQ-F1495
# 設計: develop/docs/1N-DESIGN-F1488-regenerate-and-status-json-plugins.md

_RDC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_RDC_LIB_DIR/state_store.bash"
source "$_RDC_LIB_DIR/compose_renderer.bash"
source "$_RDC_LIB_DIR/logger.bash"
source "$_RDC_LIB_DIR/generate_service.bash"

# _regenerate_service_usage()
# regenerate の Usage を表示する (RDC-REQ-F1495)
_regenerate_service_usage() {
  echo "Usage: redmine-docker-workspace regenerate [options]"
  echo ""
  echo "Regenerates only the Dockerfile, keeping the settings saved by 'generate'"
  echo "(ports, --relative-url-root, --extra-config-mount, --deployment, --log-stdout)."
  echo "Use it to apply changes in pre_build.d/ and post_build.d/."
  echo "No other generated file (docker-compose.yml, .env, config/*, themes/, files/,"
  echo "plugins/) is changed, and the migrate/check states are kept."
  echo ""
  echo "Options:"
  echo "  -v, --verbose        Verbose output"
  echo ""
  echo "After regenerate, run:"
  echo "  docker compose build"
}

# regenerate_service_run()
# 保存済みの generate 設定を変更せず、Dockerfile のみを再生成する
# args: argv...（--help/-h, -v/--verbose のみ）
# returns: 0 成功, 1 失敗
regenerate_service_run() {
  # --help は workspace チェックより先に処理する (RDC-REQ-F1495)
  local arg
  for arg in "$@"; do
    if [[ "$arg" == "--help" || "$arg" == "-h" ]]; then
      _regenerate_service_usage
      return 0
    fi
  done

  for arg in "$@"; do
    case "$arg" in
      -v|--verbose) export RDC_VERBOSE=true ;;
      *)
        echo "ERROR: Unknown option for regenerate: $arg" >&2
        echo "Run 'redmine-docker-workspace regenerate --help' for usage." >&2
        return 1
        ;;
    esac
  done

  local workspace
  workspace=$(state_store_find_workspace_root) || {
    echo "ERROR: Workspace not initialized. Run 'init' to start." >&2
    return 1
  }

  # auto 実行中の同一ワークスペースへの個別サブコマンド手動実行を防ぐ（generate と同じ扱い）
  local existing_pid
  existing_pid=$(state_store_check_auto_lock "$workspace") || {
    echo "ERROR: 'auto' is currently running for this workspace (pid: $existing_pid). Wait for it to finish before running individual subcommands." >&2
    return 1
  }

  export RDC_LOG_FILE="$workspace/redmine-docker-workspace.log"

  if ! state_store_load "$workspace"; then
    logger_error "Workspace not initialized. Run 'init' first."
    echo "ERROR: Workspace not initialized. Run 'init' to start." >&2
    return 1
  fi
  if [[ "${RDC_STATE_init_status:-}" != "done" ]]; then
    logger_error "Workspace is not initialized. Run 'init' first."
    echo "ERROR: Workspace is not initialized. Run 'init' to start." >&2
    return 1
  fi

  # RDC-REQ-F1493: generate 未完了の場合は失敗終了し generate を案内する
  if [[ "${RDC_STATE_generate_status:-}" != "done" ]]; then
    logger_error "regenerate requires a completed generate."
    echo "ERROR: generate has not been completed for this workspace." >&2
    echo "Run: redmine-docker-workspace generate" >&2
    return 1
  fi

  generate_service_resolve_image_context || return 1

  # 保存済みの設定から Dockerfile の描画入力を組み立てる (RDC-REQ-F1488)
  local deployment_build="false"
  [[ "${RDC_STATE_deployment_build:-}" == "true" ]] && deployment_build="true"
  if [[ "$deployment_build" == "true" && ! -f "$workspace/Gemfile.lock" ]]; then
    echo "ERROR: Gemfile.lock が見つかりません。" >&2
    echo "先に 'redmine-docker-workspace export-gemfile-lock' を実行して取得してください。" >&2
    return 1
  fi

  local generate_id
  generate_id=$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo "")

  export RDC_WORKSPACE_PATH="$workspace"
  export RDC_PRODUCT="$RDC_RESOLVED_PRODUCT"
  export RDC_TARGET_IMAGE_TAG="$RDC_RESOLVED_TAG"
  export RDC_DEPLOYMENT_BUILD="$deployment_build"
  export RDC_THEMES_CONTAINER_PATH="${RDC_STATE_themes_container_path:-/usr/src/redmine/themes}"
  export RDC_GENERATE_ID="$generate_id"

  logger_info "Regenerating Dockerfile (product: $RDC_PRODUCT, tag: $RDC_TARGET_IMAGE_TAG)"

  # 構文検証に失敗した場合に既存の Dockerfile を保てるよう、書き換え前に退避する
  local dockerfile="$workspace/Dockerfile"
  local backup="$workspace/Dockerfile.rdc-regenerate.bak"
  local had_dockerfile=false
  if [[ -f "$dockerfile" ]]; then
    mv -f "$dockerfile" "$backup"
    had_dockerfile=true
  fi

  if ! compose_renderer_render_dockerfile > "$dockerfile" \
     || ! generate_service_validate_dockerfile_syntax "$workspace"; then
    rm -f "$dockerfile"
    if [[ "$had_dockerfile" == "true" ]]; then
      mv -f "$backup" "$dockerfile"
    fi
    return 1
  fi
  rm -f "$backup"

  # ビルド済みイメージの generate-id ラベルと突き合わせて status が再ビルドを案内できるよう、
  # generate_completed_at のみ更新する。他の状態値は書き込まない (RDC-REQ-F1488, RDC-REQ-F1492)
  state_store_save "$workspace" "generate_completed_at" "$generate_id"

  logger_info "regenerate completed. Dockerfile written to $workspace"
  echo "regenerate completed. Only the Dockerfile was regenerated."
  echo "Next: docker compose build (in $workspace)"
  return 0
}
