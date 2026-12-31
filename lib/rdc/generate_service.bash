#!/usr/bin/env bash
# lib/rdc/generate_service.bash
# Dockerfile / compose / env 生成、plugins 配置整備を担う Service
# 根拠要件: RDC-REQ-F0301〜RDC-REQ-F0313, RDC-REQ-F1301〜RDC-REQ-F1304, RDC-REQ-F1307〜RDC-REQ-F1308

_RDC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_RDC_LIB_DIR/state_store.bash"
source "$_RDC_LIB_DIR/compose_renderer.bash"
source "$_RDC_LIB_DIR/logger.bash"
source "$_RDC_LIB_DIR/status_service.bash"
source "$_RDC_LIB_DIR/version_detector.bash"

# _generate_service_find_free_port()
# 指定ポートが使用中なら次の空きポートを返す
# args: start_port
_generate_service_port_in_use() {
  local port="${1:?port required}"

  local ss_cmd=""
  if command -v ss >/dev/null 2>&1; then
    ss_cmd="$(command -v ss)"
  elif [[ -x /usr/sbin/ss ]]; then
    ss_cmd="/usr/sbin/ss"
  elif [[ -x /usr/bin/ss ]]; then
    ss_cmd="/usr/bin/ss"
  fi

  if [[ -n "$ss_cmd" ]]; then
    "$ss_cmd" -tln 2>/dev/null | grep -q ":$port "
    return $?
  fi

  local netstat_cmd=""
  if command -v netstat >/dev/null 2>&1; then
    netstat_cmd="$(command -v netstat)"
  elif [[ -x /usr/sbin/netstat ]]; then
    netstat_cmd="/usr/sbin/netstat"
  elif [[ -x /usr/bin/netstat ]]; then
    netstat_cmd="/usr/bin/netstat"
  fi

  if [[ -n "$netstat_cmd" ]]; then
    "$netstat_cmd" -tln 2>/dev/null | grep -q ":$port "
    return $?
  fi

  # 2 means port check tools unavailable.
  return 2
}

# _generate_service_port_reserved_by_sibling_workspace()
# --targetの親ディレクトリ直下（非再帰、兄弟ディレクトリのみ）の他ワークスペースの
# .rdc_state が記録する redmine_bind のポートと一致するかを確認する (RDC-REQ-F1441)。
# ホスト上でLISTEN中かどうかだけを見る _generate_service_port_in_use() は、対象の
# コンテナがまだ起動していない（generate済みだが docker compose up -d 未実施、または
# 一旦 down 済み）他ワークスペースの予約ポートを検知できないため、これを補う。
# args: port, workspace_path（自分自身を除外するため）
# returns: 0 予約済み（使用中とみなす）, 1 予約なし
_generate_service_port_reserved_by_sibling_workspace() {
  local port="${1:?port required}"
  local workspace_path="${2:?workspace_path required}"
  local parent_dir
  parent_dir="$(dirname "$workspace_path")"
  [[ ! -d "$parent_dir" ]] && return 1

  local sibling state_file other_bind other_port
  for sibling in "$parent_dir"/*/; do
    sibling="${sibling%/}"
    [[ "$sibling" == "$workspace_path" ]] && continue
    state_file="$sibling/.rdc_state"
    [[ -f "$state_file" ]] || continue
    other_bind=$(grep "^redmine_bind=" "$state_file" 2>/dev/null | cut -d= -f2- || true)
    [[ -z "$other_bind" ]] && continue
    other_port="${other_bind##*:}"
    [[ "$other_port" == "$port" ]] && return 0
  done
  return 1
}

# args: start_port, workspace_path (optional, RDC-REQ-F1441: 指定時は兄弟ワークスペースの
# 予約ポートも回避する。省略時は従来通りホストのLISTEN状態のみで判定する)
_generate_service_find_free_port() {
  local port="${1:-38080}"
  local workspace_path="${2:-}"
  while true; do
    _generate_service_port_in_use "$port"
    local rc=$?
    case "$rc" in
      0) ((port++)) ;;
      1)
        if [[ -n "$workspace_path" ]] && _generate_service_port_reserved_by_sibling_workspace "$port" "$workspace_path"; then
          ((port++))
          continue
        fi
        echo "$port"
        return 0
        ;;
      2)
        logger_error "Cannot detect used ports: neither ss nor netstat is available in PATH or standard locations."
        echo "ERROR: Port availability check failed (ss/netstat not found)." >&2
        return 1
        ;;
      *)
        logger_error "Unexpected error while checking port usage."
        echo "ERROR: Port availability check failed." >&2
        return 1
        ;;
    esac
  done
}

# generate_service_resolve_image_context()
# .rdc_state（RDC_STATE_*）から Dockerfile の描画に使う product と tag を確定する
# generate と regenerate が同じ規則でベースイメージを決めるための共有処理
# args: なし（state_store_load 済みであること）
# sets: RDC_RESOLVED_PRODUCT, RDC_RESOLVED_TAG
# returns: 0 成功, 1 不正（explicit で image_ref 未設定、image_source が不正）
generate_service_resolve_image_context() {
  local image_ref="${RDC_STATE_image_ref:-}"
  local image_source="${RDC_STATE_image_source:-}"
  local product="${RDC_STATE_product:-redmine}"
  local tag="${RDC_STATE_target_image_tag:-latest}"

  # Backward compatibility: if image_source is missing, treat as preset.
  if [[ -z "$image_source" ]]; then
    image_source="preset"
  fi

  if [[ "$image_source" == "explicit" ]]; then
    if [[ -z "$image_ref" ]]; then
      logger_error "image_source=explicit requires image_ref in .rdc_state"
      return 1
    fi
    # Override renderer input so Dockerfile uses explicit image directly.
    product="explicit"
    tag="$image_ref"
  elif [[ "$image_source" == "preset" ]]; then
    if [[ -z "$tag" ]]; then
      tag="latest"
    fi
    if [[ -z "$product" ]]; then
      product="redmine"
    fi
  else
    logger_error "Invalid image_source value: $image_source"
    return 1
  fi

  RDC_RESOLVED_PRODUCT="$product"
  RDC_RESOLVED_TAG="$tag"
  return 0
}

# generate_service_validate_postgres_tag()
# --postgres-tag の値が Docker のタグとして妥当か検証する (RDC-REQ-F1499)
# compose の YAML へ埋め込む値のため、英数字・`_`・`.`・`-` のみ、128文字以内に限る。
# 先頭はメジャーバージョンを表す数字に限る（latest 等の指すバージョンが変わるタグは受け付けない）
# args: tag
# returns: 0 妥当, 1 不正
generate_service_validate_postgres_tag() {
  local tag="${1-}"
  [[ "$tag" =~ ^[0-9][A-Za-z0-9._-]{0,127}$ ]]
}

# generate_service_recorded_postgres_image()
# このワークスペースで使用中として記録済みのPostgreSQLイメージを標準出力へ出す (RDC-REQ-F1501, RDC-REQ-F1505)
# 記録が無く generate 済みのワークスペースは、導入前の既定値 postgres:14-alpine とみなす。
# 記録が無く generate 未実施の場合は何も出力しない（判定対象外）。
# 参照: RDC_STATE_postgres_image_tag, RDC_STATE_generate_status
# stdout: 記録値 / postgres:14-alpine / 空
# returns: 0
generate_service_recorded_postgres_image() {
  local recorded="${RDC_STATE_postgres_image_tag:-}"
  if [[ -n "$recorded" ]]; then
    echo "$recorded"
  elif [[ "${RDC_STATE_generate_status:-}" == "done" ]]; then
    echo "postgres:14-alpine"
  fi
  return 0
}

# generate_service_check_postgres_image_compat()
# 記録済みのPostgreSQLイメージと今回採用するイメージが一致するか確認する (RDC-REQ-F1501)
# 記録が無く generate 済みのワークスペースは、導入前の既定値 postgres:14-alpine とみなす。
# 記録が無く generate 未実施の場合は判定対象外。入力モードは問わない。
# args: adopted_image
# 参照: RDC_STATE_postgres_image_tag, RDC_STATE_generate_status
# returns: 0 一致または判定対象外, 1 不一致（案内を stderr へ出力）
generate_service_check_postgres_image_compat() {
  local adopted="${1:?adopted_image required}"
  local recorded
  recorded=$(generate_service_recorded_postgres_image)
  [[ -z "$recorded" ]] && return 0
  local assumed=false
  [[ -z "${RDC_STATE_postgres_image_tag:-}" ]] && assumed=true

  [[ "$recorded" == "$adopted" ]] && return 0

  local recorded_note=""
  [[ "$assumed" == "true" ]] && recorded_note="（記録なし。導入前の既定値とみなしました）"

  {
    echo "ERROR: PostgreSQLイメージが、このワークスペースで使用中のものと一致しません。"
    echo "  使用中（記録済み）: ${recorded}${recorded_note}"
    echo "  今回の指定        : ${adopted}"
    echo ""
    echo "タグが変わると、既存のDBデータを引き継げない可能性があるため、中止しました。"
    if [[ "$recorded" == postgres:* ]]; then
      echo ""
      echo "以下のように指定すればgenerateできます（DBイメージはアップグレードされません）:"
      echo "  redmine-docker-workspace generate --postgres-tag ${recorded#postgres:}"
    fi
  } >&2
  logger_error "PostgreSQL image mismatch: recorded=${recorded} adopted=${adopted}"
  return 1
}

# generate_service_run()
# generate サブコマンド全体を実行する
# args: argv...
# returns: exit_code
generate_service_run() {
  # --help は workspace チェックより先に処理する
  for arg in "$@"; do
    if [[ "$arg" == "--help" || "$arg" == "-h" ]]; then
      echo "Usage: redmine-docker-workspace generate [options]"
      echo ""
      echo "Generates Dockerfile, docker-compose.yml, and related configuration files"
      echo "in the workspace. bundle install is performed during 'docker compose build'."
      echo "Migration is separated to the 'migrate' subcommand."
      echo ""
      echo "Options:"
      echo "  --bind-host HOST     Redmine bind host (default: 127.0.0.1)"
      echo "  --bind-port PORT     Redmine host port (default: auto-detected 38080+)"
      echo "  --db-publish-port PORT  PostgreSQL host port (default: not published)"
      echo "  --db-bind-host HOST   PostgreSQL bind host when published (default: 127.0.0.1)"
      echo "  --postgres-tag TAG   PostgreSQL image tag for the db service (default: 17-alpine)"
      echo "  --relative-url-root PATH  Redmine subpath (e.g. /redmine). Omit for root (/)."
      echo "  --extra-config-mount FILENAME  Bind mount config/FILENAME into the container (repeatable)"
      echo "  --deployment         Use Gemfile.lock for reproducible bundle install (F0205)"
      echo "  --log-stdout         Write Redmine logs to STDOUT instead of log/production.log"
      echo "  -v, --verbose        Verbose output"
      echo ""
      echo "After generate, run in order:"
      echo "  1. redmine-docker-workspace prepare-db (--import-from PATH | --fresh-db | --from-external-db | --skip --reason TEXT)"
      echo "  2. docker compose build"
      echo "  3. redmine-docker-workspace migrate"
      echo "  4. docker compose up -d"
      echo "  5. redmine-docker-workspace check"
      echo ""
      echo "Note: --import-from, --fresh-db, --from-external-db, --skip, and --reason are prepare-db subcommand options, not generate."
      return 0
    fi
  done

  local workspace
  workspace=$(state_store_find_workspace_root) || {
    echo "ERROR: Workspace not initialized. Run 'init' to start." >&2
    return 1
  }

  # RDC-REQ-F1424関連: auto実行中の同一ワークスペースへの個別サブコマンド手動実行を防ぐ
  local existing_pid
  existing_pid=$(state_store_check_auto_lock "$workspace") || {
    echo "ERROR: 'auto' is currently running for this workspace (pid: $existing_pid). Wait for it to finish before running individual subcommands." >&2
    return 1
  }

  export RDC_LOG_FILE="$workspace/redmine-docker-workspace.log"
  local bind_host="127.0.0.1"
  local bind_port=""
  local pg_publish_port=""
  # RDC-REQ-F1462: PostgreSQL公開ポートのバインド先ホスト。未指定時はループバック限定
  local db_bind_host="127.0.0.1"
  local relative_url_root=""
  # RDC-REQ-F1499: PostgreSQLイメージのタグ。未指定時は compose_renderer の既定値
  local postgres_tag=""
  local postgres_tag_given=false
  local deployment_flag=false
  local log_stdout_flag=false
  local extra_config_mounts=()

  local args=("$@")
  local i=0
  while [[ $i -lt ${#args[@]} ]]; do
    case "${args[$i]}" in
      --help|-h) ((i+=1)) ;;
      --bind-host) bind_host="${args[$((i+1))]}"; ((i+=2)) ;;
      --bind-host=*) bind_host="${args[$i]#--bind-host=}"; ((i+=1)) ;;
      --bind-port) bind_port="${args[$((i+1))]}"; ((i+=2)) ;;
      --bind-port=*) bind_port="${args[$i]#--bind-port=}"; ((i+=1)) ;;
      --db-publish-port) pg_publish_port="${args[$((i+1))]}"; ((i+=2)) ;;
      --db-publish-port=*) pg_publish_port="${args[$i]#--db-publish-port=}"; ((i+=1)) ;;
      --db-bind-host) db_bind_host="${args[$((i+1))]}"; ((i+=2)) ;;
      --db-bind-host=*) db_bind_host="${args[$i]#--db-bind-host=}"; ((i+=1)) ;;
      --postgres-tag)
        if [[ $((i+1)) -ge ${#args[@]} ]]; then
          echo "ERROR: --postgres-tag requires a TAG value." >&2
          return 1
        fi
        postgres_tag="${args[$((i+1))]}"; postgres_tag_given=true; ((i+=2)) ;;
      --postgres-tag=*) postgres_tag="${args[$i]#--postgres-tag=}"; postgres_tag_given=true; ((i+=1)) ;;
      --relative-url-root) relative_url_root="${args[$((i+1))]}"; ((i+=2)) ;;
      --relative-url-root=*) relative_url_root="${args[$i]#--relative-url-root=}"; ((i+=1)) ;;
      --extra-config-mount) extra_config_mounts+=("${args[$((i+1))]}"); ((i+=2)) ;;
      --extra-config-mount=*) extra_config_mounts+=("${args[$i]#--extra-config-mount=}"); ((i+=1)) ;;
      --deployment) deployment_flag=true; ((i+=1)) ;;
      --log-stdout) log_stdout_flag=true; ((i+=1)) ;;
      -v|--verbose) export RDC_VERBOSE=true; ((i+=1)) ;;
      --redmine|--redmine=*|--redmica|--redmica=*)
        echo "ERROR: ${args[$i]%%=*} は init のオプションです。generate では指定できません。" >&2
        echo "イメージタグを変更するには init を再実行してください:" >&2
        echo "  redmine-docker-workspace init --target WORKSPACE ${args[$i]%%=*} TAG" >&2
        return 1
        ;;
      *) ((i+=1)) ;;
    esac
  done

  # Validate --relative-url-root (F0315)
  if [[ -n "$relative_url_root" ]]; then
    if [[ "$relative_url_root" == "/" ]] || \
       [[ ! "$relative_url_root" =~ ^/ ]] || \
       [[ "$relative_url_root" =~ /$ ]]; then
      echo "ERROR: Invalid --relative-url-root value: '${relative_url_root}'" >&2
      echo "  Expected: starts with '/', no trailing '/', not '/' alone." >&2
      echo "  Example:  --relative-url-root /redmine" >&2
      return 1
    fi
  fi

  # Validate --postgres-tag (RDC-REQ-F1499)
  if [[ "$postgres_tag_given" == "true" ]] && ! generate_service_validate_postgres_tag "$postgres_tag"; then
    echo "ERROR: Invalid --postgres-tag value: '${postgres_tag}'" >&2
    echo "  Expected: starts with the major version number; letters, digits, '_', '.', '-' only (up to 128 chars)." >&2
    echo "  Tags that do not pin the major version (latest, alpine, bookworm, ...) are not accepted." >&2
    echo "  Example:  --postgres-tag 17-alpine" >&2
    return 1
  fi

  # Validate --extra-config-mount (F1302, F1303)
  local extra_config_mount_filename
  for extra_config_mount_filename in "${extra_config_mounts[@]:-}"; do
    [[ -z "$extra_config_mount_filename" ]] && continue
    if [[ "$extra_config_mount_filename" == /* || "$extra_config_mount_filename" == *..* ]]; then
      echo "ERROR: Invalid --extra-config-mount value: '${extra_config_mount_filename}'" >&2
      echo "  Expected: a relative path under config/, without '..' and not starting with '/'." >&2
      echo "  Example:  --extra-config-mount queue.yml" >&2
      return 1
    fi
    if [[ ! -f "$workspace/config/$extra_config_mount_filename" ]]; then
      echo "ERROR: config/${extra_config_mount_filename} not found in workspace." >&2
      echo "  Create the file before running generate, e.g.:" >&2
      echo "    touch ${workspace}/config/${extra_config_mount_filename}" >&2
      return 1
    fi
  done

  # Load state
  if ! state_store_load "$workspace"; then
    logger_error "Workspace not initialized. Run 'init' first."
    return 1
  fi

  # Guard: workspace must be fully initialized (not just cleaned)
  if [[ "${RDC_STATE_init_status:-}" != "done" ]]; then
    logger_error "Workspace is not initialized. Run 'init' first."
    return 1
  fi

  # Guard: compose must not be running during generate (F0304A)
  if ! generate_service_ensure_compose_not_running "$workspace"; then
    return 1
  fi

  # --deployment: Gemfile.lock 存在チェック (F0206)
  if [[ "$deployment_flag" == "true" ]]; then
    if [[ ! -f "$workspace/Gemfile.lock" ]]; then
      echo "ERROR: Gemfile.lock が見つかりません。" >&2
      echo "先に 'redmine-docker-workspace export-gemfile-lock' を実行して取得してください。" >&2
      return 1
    fi
    export RDC_DEPLOYMENT_BUILD=true
  else
    export RDC_DEPLOYMENT_BUILD=false
  fi

  local mode="${RDC_STATE_mode:-}"
  generate_service_resolve_image_context || return 1
  local product="$RDC_RESOLVED_PRODUCT"
  local tag="$RDC_RESOLVED_TAG"

  # RDC-REQ-F1499/F1501: 採用するPostgreSQLイメージを確定し、記録済みのものと一致するか確認する。
  # 破壊的再generateの確認・状態リセットより前に判定し、不一致時は何も変更しない。
  local postgres_image
  if [[ "$postgres_tag_given" == "true" ]]; then
    postgres_image="postgres:${postgres_tag}"
  else
    postgres_image="$COMPOSE_RENDERER_DEFAULT_POSTGRES_IMAGE"
  fi
  generate_service_check_postgres_image_compat "$postgres_image" || return 1
  export RDC_POSTGRES_IMAGE="$postgres_image"

  # Detect current generate status to determine if this is a re-generate
  local prev_gen="${RDC_STATE_generate_status:-pending}"
  # Destructive re-generate confirmation (F0003A/B/C)
  if [[ "$prev_gen" == "done" ]] && ! generate_service_confirm_destructive_regenerate "$workspace"; then
    return 1
  fi
  if [[ "$prev_gen" == "done" ]]; then
    # Re-generate after plugin change: reset downstream
    state_store_save_many "$workspace" \
      "migrate_status=pending" \
      "check_status=pending"
    logger_info "Re-generating: migrate and check states reset to pending."
  fi

  # Resolve ports
  if [[ -z "$bind_port" ]]; then
    bind_port=$(_generate_service_find_free_port 38080 "$workspace") || return 1
  fi

  local redmine_bind="${bind_host}:${bind_port}"

  logger_info "Generating Docker workspace files (product: $product, tag: $tag)"

  local generate_completed_at
  generate_completed_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || echo "")

  # Export context for renderer
  export RDC_WORKSPACE_PATH="$workspace"
  export RDC_PRODUCT="$product"
  export RDC_TARGET_IMAGE_TAG="$tag"
  export RDC_REDMINE_BIND="$redmine_bind"
  export RDC_PG_PUBLISH_PORT="$pg_publish_port"
  export RDC_PG_BIND_HOST="$db_bind_host"
  export RDC_RELATIVE_URL_ROOT="$relative_url_root"
  export RDC_GENERATE_ID="$generate_completed_at"
  export RDC_LOG_STDOUT="$log_stdout_flag"
  local extra_config_mounts_joined=""
  if [[ ${#extra_config_mounts[@]} -gt 0 ]]; then
    extra_config_mounts_joined=$(IFS=,; echo "${extra_config_mounts[*]}")
  fi
  export RDC_EXTRA_CONFIG_MOUNTS="$extra_config_mounts_joined"

  # rootless Docker では GID 0 がホスト実ユーザーの実プライマリGIDへ自動的にマップされるため、
  # container_gid に 0 を渡す (RDC-REQ-F1010, develop/docs/15-DESIGN-RDC-rootless-permission-scheme.md)。
  # rootful の場合は compose_renderer 側の既定値 ($(id -g)) をそのまま使うため、ここでは export しない。
  if docker_is_rootless; then
    export RDC_CONTAINER_GID="0"
  fi

  # Detect themes path from image (can be overridden via RDC_THEMES_CONTAINER_PATH for testing)
  local themes_container_path="${RDC_THEMES_CONTAINER_PATH:-}"
  if [[ -z "$themes_container_path" ]]; then
    if [[ "${RDC_ALLOW_MOCK:-}" == "1" ]]; then
      themes_container_path="/usr/src/redmine/themes"
    else
      local themes_path
      themes_path=$(generate_service_detect_themes_path "$product" "$tag") || themes_path="/usr/src/redmine/themes"
      themes_container_path="$themes_path"
    fi
  fi
  export RDC_THEMES_CONTAINER_PATH="$themes_container_path"

  local compose_dir="$workspace"

  RDC_DB_PASSWORD_SOURCE=""
  RDC_DB_PASSWORD_VALUE=""
  if ! generate_service_resolve_db_password "$compose_dir"; then
    return 1
  fi
  local db_password="${RDC_DB_PASSWORD_VALUE:-}"

  compose_renderer_render_dockerfile > "$compose_dir/Dockerfile"
  if ! generate_service_validate_dockerfile_syntax "$compose_dir"; then
    return 1
  fi
  compose_renderer_render_compose    > "$compose_dir/docker-compose.yml"

  if [[ "${RDC_DB_PASSWORD_SOURCE:-}" == "existing_env" ]]; then
    logger_info "Using DB_PASSWORD from existing .env"
  else
    generate_service_write_db_password_to_env "$compose_dir/.env" "$db_password"
  fi
  generate_service_ensure_secret_key_base "$compose_dir/.env"
  chmod 600 "$compose_dir/.env"

  # For subpath routing, generate Rackup override mounted to /usr/src/redmine/config.ru
  if [[ -n "$relative_url_root" ]]; then
    compose_renderer_render_rackup > "$compose_dir/rdc-config.ru"
  else
    rm -f "$compose_dir/rdc-config.ru"
  fi

  # Prepare plugins
  generate_service_prepare_plugins "$workspace" "$mode"

  # Prepare themes and files from source (passenger/workspace modes)
  generate_service_prepare_themes "$workspace" "$mode"
  generate_service_prepare_files "$workspace" "$mode"

  # Extract configuration.yml.example from official image, then apply source configuration.yml if available
  generate_service_extract_configuration_example "$workspace" "$product" "$tag"
  generate_service_apply_source_configuration_yml "$workspace" "$mode"

  # Save port to state
  state_store_save_many "$workspace" \
    "redmine_bind=${redmine_bind}" \
    "postgres_publish_port=${pg_publish_port}" \
    "postgres_bind_host=${db_bind_host}" \
    "postgres_image_tag=${postgres_image}" \
    "relative_url_root=${relative_url_root}" \
    "extra_config_mounts=${extra_config_mounts_joined}" \
    "generate_completed_at=${generate_completed_at}" \
    "generate_status=done" \
    "deployment_build=${deployment_flag}" \
    "log_stdout=${log_stdout_flag}" \
    "themes_container_path=${themes_container_path}"

  logger_info "generate completed. Compose files written to $compose_dir"
  echo "generate completed."

  status_service_display_after_subcommand "$workspace"
  return 0
}

# _generate_service_buildx_supports_check()
# 使用中の docker buildx が --check オプションに対応しているか判定する (RDC-REQ-F1484, RDC-REQ-F1485)
# --check は Buildx 0.15.0 以降で利用可能（公式ドキュメント記載の要件）
# returns: 0 対応している, 1 対応していない（バージョン取得不能時も1）
_generate_service_buildx_supports_check() {
  local version_output
  version_output=$(docker buildx version 2>/dev/null) || return 1
  local version
  version=$(echo "$version_output" | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1 | sed 's/^v//')
  [[ -z "$version" ]] && return 1
  local threshold="0.15.0"
  local lower
  lower=$(printf '%s\n%s\n' "$threshold" "$version" | sort -V | head -1)
  [[ "$lower" == "$threshold" ]]
}

# generate_service_validate_dockerfile_syntax()
# 生成した Dockerfile 全体の構文を docker buildx build --check で検証する (RDC-REQ-F1484)
# 使用中の buildx が --check 未対応の場合は検証をスキップし警告を表示する (RDC-REQ-F1485)
# args: compose_dir
# returns: 0 構文OK・または検証スキップ, 1 構文エラー（エラー内容は logger_error で出力済み）
generate_service_validate_dockerfile_syntax() {
  local compose_dir="${1:?compose_dir required}"

  if [[ "${RDC_ALLOW_MOCK:-}" == "1" ]]; then
    if [[ "${RDC_MOCK_BUILDX_CHECK_UNSUPPORTED:-}" == "1" ]]; then
      logger_info "Warning: docker buildx does not support '--check' (Buildx 0.15.0+ required). Skipping Dockerfile syntax validation."
      return 0
    fi
    if [[ "${RDC_MOCK_DOCKERFILE_SYNTAX_INVALID:-}" == "1" ]]; then
      logger_error "Generated Dockerfile failed syntax check:"
      echo "${RDC_MOCK_DOCKERFILE_SYNTAX_ERROR:-mock syntax error}" >&2
      return 1
    fi
    return 0
  fi

  if ! _generate_service_buildx_supports_check; then
    logger_info "Warning: docker buildx does not support '--check' (Buildx 0.15.0+ required). Skipping Dockerfile syntax validation."
    return 0
  fi

  local check_output
  if ! check_output=$(docker buildx build --check "$compose_dir" 2>&1); then
    logger_error "Generated Dockerfile failed syntax check:"
    echo "$check_output" >&2
    return 1
  fi
  return 0
}

# generate_service_resolve_db_password()
# .env / 環境変数 / 対話入力の優先順位で DB_PASSWORD を確定する
# args: compose_dir
# sets: RDC_DB_PASSWORD_SOURCE, RDC_DB_PASSWORD_VALUE
# returns: 0 on success, 1 on failure
generate_service_resolve_db_password() {
  local compose_dir="${1:?compose_dir required}"
  local env_file="$compose_dir/.env"

  local existing_password=""
  if [[ -f "$env_file" ]]; then
    existing_password=$(generate_service_read_db_password_from_env "$env_file")
    if [[ -n "$existing_password" ]]; then
      RDC_DB_PASSWORD_SOURCE="existing_env"
      RDC_DB_PASSWORD_VALUE="$existing_password"
      return 0
    fi
  fi

  if [[ -n "${DB_PASSWORD:-}" ]]; then
    RDC_DB_PASSWORD_SOURCE="process_env"
    RDC_DB_PASSWORD_VALUE="$DB_PASSWORD"
    return 0
  fi

  if [[ -t 0 ]]; then
    local entered_password=""
    local confirmed_password=""
    while true; do
      read -r -s -p "Enter DB_PASSWORD for .env: " entered_password
      echo
      if [[ -z "$entered_password" ]]; then
        echo "ERROR: DB_PASSWORD cannot be empty." >&2
        continue
      fi
      read -r -s -p "Confirm DB_PASSWORD: " confirmed_password
      echo
      if [[ "$entered_password" != "$confirmed_password" ]]; then
        echo "ERROR: Passwords do not match. Please retry." >&2
        continue
      fi
      RDC_DB_PASSWORD_SOURCE="prompt"
      RDC_DB_PASSWORD_VALUE="$entered_password"
      return 0
    done
  fi

  logger_error "Cannot determine DB_PASSWORD in non-interactive mode."
  echo "ERROR: DB_PASSWORD is not set and .env has no DB_PASSWORD." >&2
  echo "Create .env with DB_PASSWORD or set DB_PASSWORD in the environment." >&2
  return 1
}

# generate_service_read_db_password_from_env()
# .env から DB_PASSWORD を取得する
# args: env_file
# stdout: password (empty if not found)
generate_service_read_db_password_from_env() {
  local env_file="${1:?env_file required}"
  grep '^DB_PASSWORD=' "$env_file" 2>/dev/null | head -n 1 | cut -d= -f2-
}

# generate_service_write_db_password_to_env()
# .env へ DB_PASSWORD を反映する（既存ファイルがあれば追記・更新）
# args: env_file, db_password
generate_service_write_db_password_to_env() {
  local env_file="${1:?env_file required}"
  local db_password="${2:?db_password required}"

  touch "$env_file"
  if grep -q '^DB_PASSWORD=' "$env_file" 2>/dev/null; then
    local tmpfile
    tmpfile=$(mktemp)
    grep -v '^DB_PASSWORD=' "$env_file" > "$tmpfile" || true
    echo "DB_PASSWORD=${db_password}" >> "$tmpfile"
    mv "$tmpfile" "$env_file"
  else
    echo "DB_PASSWORD=${db_password}" >> "$env_file"
  fi
}

# generate_service_ensure_secret_key_base()
# .env に SECRET_KEY_BASE が無ければ openssl で生成して書き込む（RDC-REQ-F0303F）
# 既存値がある場合は何もしない
# args: env_file
generate_service_ensure_secret_key_base() {
  local env_file="${1:?env_file required}"

  touch "$env_file"
  if grep -q '^SECRET_KEY_BASE=' "$env_file" 2>/dev/null; then
    return 0
  fi

  local secret_key_base
  secret_key_base=$(openssl rand -hex 64)
  echo "SECRET_KEY_BASE=${secret_key_base}" >> "$env_file"
}

# generate_service_prepare_plugins()
# mode ごとの plugins 配置を整える
# args: workspace_path, mode
generate_service_prepare_plugins() {
  local workspace_path="${1:?workspace_path required}"
  local mode="${2:-}"
  local plugins_dir="$workspace_path/plugins"
  mkdir -p "$plugins_dir"

  case "$mode" in
    passenger)
      # Copy from redmine_root/plugins if available
      local redmine_root="${RDC_STATE_redmine_root:-}"
      if [[ -n "$redmine_root" && -d "$redmine_root/plugins" ]]; then
        rsync -a --exclude='.gitkeep' "$redmine_root/plugins/" "$plugins_dir/" 2>/dev/null || \
          cp -r "$redmine_root/plugins/." "$plugins_dir/" 2>/dev/null || true
        logger_info "Plugins copied from $redmine_root/plugins"
      fi
      ;;
    workspace)
      # Copy from source workspace plugins if not already present
      local source_workspace="${RDC_STATE_source_workspace:-}"
      if [[ -n "$source_workspace" && -d "$source_workspace/plugins" ]]; then
        rsync -a --exclude='.gitkeep' "$source_workspace/plugins/" "$plugins_dir/" 2>/dev/null || \
          cp -r "$source_workspace/plugins/." "$plugins_dir/" 2>/dev/null || true
        logger_info "Plugins copied from source workspace"
      fi
      if [[ -n "$source_workspace" && -d "$source_workspace/.rdc_plugins" ]]; then
        mkdir -p "$workspace/.rdc_plugins"
        rsync -a "$source_workspace/.rdc_plugins/" "$workspace/.rdc_plugins/" 2>/dev/null || \
          cp -r "$source_workspace/.rdc_plugins/." "$workspace/.rdc_plugins/" 2>/dev/null || true
        logger_info "Plugin metadata copied from source workspace"
      fi
      ;;
    new|*)
      # No plugins to copy for new mode
      ;;
  esac
  return 0
}

# generate_service_prepare_themes()
# mode ごとの themes 配置を整える
# passenger: redmine_root/public/themes/（なければ themes/）→ workspace/themes/
# workspace: source_workspace/themes/ → workspace/themes/
# new: no-op
# args: workspace_path, mode
generate_service_prepare_themes() {
  local workspace_path="${1:?workspace_path required}"
  local mode="${2:-}"
  local themes_dir="$workspace_path/themes"
  mkdir -p "$themes_dir"

  case "$mode" in
    passenger)
      local redmine_root="${RDC_STATE_redmine_root:-}"
      if [[ -z "$redmine_root" ]]; then return 0; fi
      local src=""
      if [[ -d "$redmine_root/public/themes" ]]; then
        src="$redmine_root/public/themes"
      elif [[ -d "$redmine_root/themes" ]]; then
        src="$redmine_root/themes"
      fi
      if [[ -n "$src" ]]; then
        rsync -a --exclude='.gitkeep' "$src/" "$themes_dir/" 2>/dev/null || \
          cp -r "$src/." "$themes_dir/" 2>/dev/null || true
        logger_info "Themes copied from $src"
      fi
      ;;
    workspace)
      local source_workspace="${RDC_STATE_source_workspace:-}"
      if [[ -n "$source_workspace" && -d "$source_workspace/themes" ]]; then
        rsync -a --exclude='.gitkeep' "$source_workspace/themes/" "$themes_dir/" 2>/dev/null || \
          cp -r "$source_workspace/themes/." "$themes_dir/" 2>/dev/null || true
        logger_info "Themes copied from source workspace"
      fi
      ;;
    new|*)
      ;;
  esac
  return 0
}

# generate_service_prepare_files()
# mode ごとの files 配置を整える
# passenger: redmine_root/files/ → workspace/files/
# workspace: source_workspace/files/ → workspace/files/
# new: no-op
# args: workspace_path, mode
generate_service_prepare_files() {
  local workspace_path="${1:?workspace_path required}"
  local mode="${2:-}"
  local files_dir="$workspace_path/files"
  mkdir -p "$files_dir"

  case "$mode" in
    passenger)
      local redmine_root="${RDC_STATE_redmine_root:-}"
      if [[ -n "$redmine_root" && -d "$redmine_root/files" ]]; then
        rsync -a --exclude='.gitkeep' "$redmine_root/files/" "$files_dir/" 2>/dev/null || \
          cp -r "$redmine_root/files/." "$files_dir/" 2>/dev/null || true
        logger_info "Files copied from $redmine_root/files"
      fi
      ;;
    workspace)
      local source_workspace="${RDC_STATE_source_workspace:-}"
      if [[ -n "$source_workspace" && -d "$source_workspace/files" ]]; then
        rsync -a --exclude='.gitkeep' "$source_workspace/files/" "$files_dir/" 2>/dev/null || \
          cp -r "$source_workspace/files/." "$files_dir/" 2>/dev/null || true
        logger_info "Files copied from source workspace"
      fi
      ;;
    new|*)
      ;;
  esac
  return 0
}

# generate_service_apply_source_configuration_yml()
# passenger/workspace モードでコピー元の configuration.yml を優先適用する
# イメージ由来の example より後に呼ぶこと
# args: workspace_path, mode
generate_service_apply_source_configuration_yml() {
  local workspace_path="${1:?workspace_path required}"
  local mode="${2:-}"
  local dest="$workspace_path/config/configuration.yml"

  case "$mode" in
    passenger)
      local redmine_root="${RDC_STATE_redmine_root:-}"
      local src="$redmine_root/config/configuration.yml"
      if [[ -n "$redmine_root" && -f "$src" ]]; then
        cp "$src" "$dest"
        logger_info "configuration.yml copied from $src"
      fi
      ;;
    workspace)
      local source_workspace="${RDC_STATE_source_workspace:-}"
      local src="$source_workspace/config/configuration.yml"
      if [[ -n "$source_workspace" && -f "$src" ]]; then
        cp "$src" "$dest"
        logger_info "configuration.yml copied from source workspace"
      fi
      ;;
    new|*)
      ;;
  esac
  return 0
}

# generate_service_extract_configuration_example()
# 公式イメージから configuration.yml.example を抽出する
# args: workspace_path, product, image_tag
generate_service_extract_configuration_example() {
  local workspace_path="${1:?workspace_path required}"
  local product="${2:?product required}"
  local image_tag="${3:?image_tag required}"
  local config_dir="$workspace_path/config"
  local configuration_example_path="$config_dir/configuration.yml.example"
  local configuration_path="$config_dir/configuration.yml"
  
  mkdir -p "$config_dir"

  if [[ "${RDC_ALLOW_MOCK:-}" == "1" && "${RDC_MOCK_SKIP_IMAGE_EXTRACT:-}" == "1" ]]; then
    generate_service_write_configuration_yml "$configuration_path"
    cp "$configuration_path" "$configuration_example_path"
    generate_service_write_database_yml "$config_dir"
    generate_service_write_additional_environment_rb "$config_dir"
    state_store_save "$workspace_path" "redmine_version" "unknown"
    state_store_save "$workspace_path" "base_image_digest" "unknown"
    state_store_save "$workspace_path" "ruby_version" "unknown"
    logger_info "Mock: skipping configuration extract from image (RDC_MOCK_SKIP_IMAGE_EXTRACT=1)"
    return 0
  fi

  local image_name
  image_name=$(compose_renderer_resolve_image_name "$product" "$image_tag")
  local container_id
  local pull_succeeded=true

  # Pull image with spinner; show final status after completion.
  logger_info "Pulling image: ${image_name} ..."
  local pull_log
  pull_log=$(mktemp)
  docker pull "$image_name" > "$pull_log" 2>&1 &
  local pull_pid=$!
  logger_show_spinner "$pull_pid" "Pulling ${image_name}"
  if ! wait "$pull_pid"; then
    logger_info "Warning: Could not pull image ${image_name}"
    pull_succeeded=false
  fi
  cat "$pull_log"
  rm -f "$pull_log"

  # RDC-REQ-F0407是正: base_image_digest はpull直後のベースイメージを指す不変値。
  # docker compose build 後に作られるローカルイメージ（plugins/gem等を組み込んだ実体）の
  # digestとは別物であり、build後にこの値を再取得・更新することはない
  # （develop/docs/18-DESIGN-F1413-redmine-version-and-digest.md 1.1節）。
  local base_image_digest="unknown"
  if [[ -n "${RDC_MOCK_BASE_IMAGE_DIGEST:-}" ]]; then
    base_image_digest="$RDC_MOCK_BASE_IMAGE_DIGEST"
  elif [[ "${RDC_ALLOW_MOCK:-}" != "1" ]]; then
    base_image_digest=$(docker inspect \
      --format='{{if .RepoDigests}}{{index .RepoDigests 0}}{{else}}{{.Id}}{{end}}' \
      "$image_name" 2>/dev/null || echo "unknown")
  fi
  state_store_save "$workspace_path" "base_image_digest" "$base_image_digest"

  # RDC-REQ-F1458: ENV RUBY_VERSIONはビルド時に自己検証済みの値であり、docker inspectのみで
  # 取得できる（コンテナの作成・起動は不要）。base_image_digestの取得と同タイミングで行う。
  local ruby_version="unknown"
  if [[ -n "${RDC_MOCK_RUBY_VERSION:-}" ]]; then
    ruby_version="$RDC_MOCK_RUBY_VERSION"
  elif [[ "${RDC_ALLOW_MOCK:-}" != "1" ]]; then
    ruby_version=$(docker inspect --format '{{json .Config.Env}}' "$image_name" 2>/dev/null | \
      grep -o '"RUBY_VERSION=[^"]*"' | sed -E 's/"RUBY_VERSION=([^"]*)"/\1/' || true)
    [[ -z "$ruby_version" ]] && ruby_version="unknown"
  fi
  state_store_save "$workspace_path" "ruby_version" "$ruby_version"

  # Create temporary container and copy configuration.yml.example
  container_id=$(docker create "$image_name" /bin/sh 2>/dev/null) || {
    if [[ "$pull_succeeded" == "false" ]]; then
      logger_error "Image not available from registry and not found locally: $image_name"
      if [[ "$image_name" == futuremine/redmine:* ]]; then
        logger_error "Hint: futuremine/redmine tags are built on demand and may not cover every Redmine release yet."
        logger_error "      To use the official image instead, re-run with: --base-image redmine:${image_tag}"
      fi
      return 1
    fi
    logger_error "Could not create temporary container from $image_name"
    return 1
  }
  
  if [[ -n "$container_id" ]]; then
    if docker cp "$container_id:/usr/src/redmine/config/configuration.yml.example" "$configuration_example_path" 2>/dev/null; then
      logger_info "Extracted configuration.yml.example from $image_name"
      # Copy to configuration.yml so bind mount doesn't create a directory
      cp "$configuration_example_path" "$configuration_path"
    else
      logger_error "Could not extract configuration.yml.example from $image_name"
      docker rm -f "$container_id" 2>/dev/null || true
      return 1
    fi

    # RDC-REQ-F1307: additional_environment.rb.example の抽出・scaffold
    local additional_env_example_path="$config_dir/additional_environment.rb.example"
    local additional_env_path="$config_dir/additional_environment.rb"
    if docker cp "$container_id:/usr/src/redmine/config/additional_environment.rb.example" "$additional_env_example_path" 2>/dev/null; then
      logger_info "Extracted additional_environment.rb.example from $image_name"
      if [[ ! -f "$additional_env_path" ]]; then
        cp "$additional_env_example_path" "$additional_env_path"
      fi
    else
      logger_info "Warning: Could not extract additional_environment.rb.example from $image_name"
    fi

    # RDC-REQ-F1413: イメージ内部から実バージョンを検出する（target_image_tag が latest 等の
    # 非セマンティックバージョンタグであっても、実際にビルドされているバージョンを取得する）
    # RDC-REQ-F1444: product はレンダリング用途（explicit時は"explicit"という無意味な値になる）
    # であり信頼できないため、バージョン検出にはイメージ内部のファイルから改めて検出した
    # detected_product を使う（渡された product は使わない）。
    local detected_product="unknown"
    local detected_version="unknown"
    if [[ -n "${RDC_MOCK_IMAGE_VERSION:-}" ]]; then
      detected_version="$RDC_MOCK_IMAGE_VERSION"
      detected_product="${RDC_MOCK_DETECTED_PRODUCT:-$product}"
    elif [[ "${RDC_ALLOW_MOCK:-}" != "1" ]]; then
      local version_tmp
      version_tmp=$(mktemp -d)
      docker cp "$container_id:/usr/src/redmine/VERSION" "$version_tmp/VERSION" 2>/dev/null || true
      mkdir -p "$version_tmp/lib/redmine" "$version_tmp/lib/redmica"
      docker cp "$container_id:/usr/src/redmine/lib/redmine/version.rb" "$version_tmp/lib/redmine/version.rb" 2>/dev/null || true
      docker cp "$container_id:/usr/src/redmine/lib/redmica/version.rb" "$version_tmp/lib/redmica/version.rb" 2>/dev/null || true
      detected_product=$(version_detector_detect_product_from_root "$version_tmp")
      detected_version=$(version_detector_detect_from_root "$detected_product" "$version_tmp")
      rm -rf "$version_tmp"
    fi
    state_store_save "$workspace_path" "redmine_version" "$detected_version"
    # RDC-REQ-F1444: .rdc_stateのproductが未設定（explicit時等）の場合に限り、検出結果で埋める。
    # presetモード（既にproductが設定済み）では宣言済みの値を優先し上書きしない。
    if [[ -z "${RDC_STATE_product:-}" && "$detected_product" != "unknown" ]]; then
      state_store_save "$workspace_path" "product" "$detected_product"
    fi

    docker rm -f "$container_id" 2>/dev/null || true
  fi

  if [[ ! -f "$configuration_path" ]]; then
    generate_service_write_configuration_yml "$configuration_path"
  fi

  # RDC-REQ-F1307: additional_environment.rb.example が取得できなかった場合のフォールバック
  # （bind mount先が未存在だと Docker が空ディレクトリを自動作成し Rails 起動がクラッシュするため必須）
  generate_service_write_additional_environment_rb "$config_dir"

  # Generate database.yml so compose bind-mount provides it reliably
  generate_service_write_database_yml "$config_dir"

  return 0
}

# generate_service_write_configuration_yml()
# config/configuration.yml のプレースホルダを生成する
# args: configuration_path
generate_service_write_configuration_yml() {
  local configuration_path="${1:?configuration_path required}"
  cat > "$configuration_path" <<'CFGEOF'
# Generated by redmine-docker-workspace.
# Add Redmine configuration overrides here when needed.
CFGEOF
}

# generate_service_write_additional_environment_rb()
# config/additional_environment.rb が無ければプレースホルダを生成する（RDC-REQ-F1307）
# 既存ファイルがある場合は上書きしない
# args: config_dir
generate_service_write_additional_environment_rb() {
  local config_dir="${1:?config_dir required}"
  local path="$config_dir/additional_environment.rb"
  [[ -f "$path" ]] && return 0
  cat > "$path" <<'AEEOF'
# Generated by redmine-docker-workspace.
# Add Rails::Initializer statements here when needed (see additional_environment.rb.example).
AEEOF
}

# generate_service_write_database_yml()
# config/database.yml を生成する（ERB形式でパスワードを環境変数から読む）
# args: config_dir
generate_service_write_database_yml() {
  local config_dir="${1:?config_dir required}"
  cat > "$config_dir/database.yml" <<'DBEOF'
production:
  adapter: postgresql
  database: redmine
  host: db
  port: 5432
  username: redmine
  password: <%= ENV["REDMINE_DB_PASSWORD"] %>
  encoding: utf8
DBEOF
}

# generate_service_detect_themes_path()
# イメージ内の themes ディレクトリパスを検出する
# stdout: コンテナ内のパス（新しく順序で試行）
# args: product, image_tag
generate_service_detect_themes_path() {
  local product="${1:?product required}"
  local image_tag="${2:?image_tag required}"
  local image_name
  image_name=$(compose_renderer_resolve_image_name "$product" "$image_tag")

  # Probe inside the image without creating reusable containers.
  # Fall back to /usr/src/redmine/themes when the image is unavailable locally.
  local result
  result=$(docker run --rm "$image_name" sh -c \
    'if [ -d /usr/src/redmine/themes ]; then echo /usr/src/redmine/themes; elif [ -d /usr/src/redmine/public/themes ]; then echo /usr/src/redmine/public/themes; else echo /usr/src/redmine/themes; fi' 2>/dev/null) || result="/usr/src/redmine/themes"

  echo "$result"
  return 0
}

# generate_service_ensure_compose_not_running()
# compose が稼働中なら失敗し down を案内する
# args: workspace_path
# returns: 0 if not running, 1 if running
generate_service_ensure_compose_not_running() {
  local workspace_path="${1:?workspace_path required}"
  local compose_dir="$workspace_path"
  
  # Mock support for tests
  if [[ "${RDC_MOCK_COMPOSE_RUNNING:-}" == "true" ]]; then
    logger_error "Compose project is running. Run 'docker compose down' in $compose_dir first."
    return 1
  fi
  if [[ "${RDC_MOCK_COMPOSE_RUNNING:-}" == "false" ]]; then
    return 0
  fi
  # Global mock: bypass check in test environments
  if [[ "${RDC_ALLOW_MOCK:-}" == "1" ]]; then
    return 0
  fi
  
  if [[ ! -f "$compose_dir/docker-compose.yml" ]]; then
    return 0
  fi
  
  # Check if any container is running in this compose project
  if (cd "$compose_dir" && docker compose ps --services --filter "status=running" 2>/dev/null | grep -q .); then
    logger_error "Compose project is running. Configuration changes during execution may cause inconsistency."
    echo "ERROR: Compose containers are running. Please stop them first:" >&2
    echo "  docker compose down" >&2
    echo "Then retry 'generate'." >&2
    return 1
  fi
  return 0
}

# generate_service_confirm_destructive_regenerate()
# 逆行再生成時に確認プロンプトを制御する（非対話環境では --force 必須）
# args: workspace_path
# returns: 0 to proceed, 1 to cancel
generate_service_confirm_destructive_regenerate() {
  local workspace_path="${1:?workspace_path required}"
  
  local prev_check="${RDC_STATE_check_status:-pending}"
  # check が done 状態で再 generate される場合は逆行
  if [[ "$prev_check" != "done" ]]; then
    return 0
  fi
  
  # Already confirmed via --force
  if [[ "${RDC_FORCE:-}" == "true" ]]; then
    return 0
  fi
  
  # Non-interactive environment: require --force
  if [[ ! -t 0 ]]; then
    logger_error "Destructive regenerate in non-interactive mode requires --force flag."
    echo "ERROR: This operation would invalidate the current check status." >&2
    echo "In non-interactive environments, use --force to proceed:" >&2
    echo "  redmine-docker-workspace generate --force" >&2
    return 1
  fi
  
  # Interactive: show confirmation prompt
  echo "WARNING: This will regenerate Docker configuration and invalidate check status." >&2
  read -p "Proceed with regenerate? [y/N] " -n 1 -r -e
  echo
  if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    logger_info "Regenerate cancelled by user."
    return 1
  fi
  return 0
}
