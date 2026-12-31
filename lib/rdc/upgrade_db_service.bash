#!/usr/bin/env bash
# lib/rdc/upgrade_db_service.bash
# upgrade-db サブコマンド: ワークスペースの db サービスの PostgreSQL イメージを切り替え、
# DB データを論理バックアップ（pg_dump）経由で移行する
# 根拠要件: RDC-REQ-F1502〜RDC-REQ-F1512
# 設計: develop/docs/1P-DESIGN-F1502-upgrade-db.md

_RDC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# dump のファイル名書式: upgrade_db_from_<旧タグ>_<YYYYMMDD-HHMMSS>.dump
_UPGRADE_DB_DUMP_NAME_REGEX='^upgrade_db_from_(.+)_[0-9]{8}-[0-9]{6}\.dump$'

_upgrade_db_service_usage() {
  echo "Usage: redmine-docker-workspace upgrade-db --postgres-tag TAG"
  echo "       redmine-docker-workspace upgrade-db --restore DUMP_PATH"
  echo ""
  echo "Upgrade the PostgreSQL image of the workspace DB. The DB data is replaced:"
  echo "a pg_dump taken just before the switch is restored into a new empty DB."
  echo ""
  echo "Options:"
  echo "  --postgres-tag TAG   Target PostgreSQL image tag (repository is fixed to 'postgres')."
  echo "                       The tag must start with the major version (e.g. 17-alpine)."
  echo "                       Nothing is changed if it equals the recorded tag."
  echo "  --restore DUMP_PATH  Restore the DB from a dump taken by upgrade-db, switching the image"
  echo "                       back to the tag in the dump file name (the current DB data is replaced)."
  echo "                       Mutually exclusive with --postgres-tag."
  echo "  -f, --force          Skip the confirmation prompt (required in non-interactive environments"
  echo "                       when the DB data is replaced)"
  echo "  -v, --verbose        Verbose output"
  echo ""
  echo "Notes:"
  echo "  - The dump is saved as dbdump/upgrade_db_from_<old tag>_<timestamp>.dump and is not deleted"
  echo "    automatically."
  echo "  - If a step fails after the old DB volume was removed, restore with:"
  echo "      redmine-docker-workspace upgrade-db --restore <dump path>"
  echo "  - After a successful upgrade, run docker compose build, migrate, docker compose up -d and check again."
}

# upgrade_db_service_tag_from_dump_name()
# upgrade-db が作る dump のファイル名から復元先のタグを取り出す (RDC-REQ-F1510)
# 末尾の固定書式（日時）を除いた部分をタグとする。タグには _ を含められるため、末尾から切り分ける。
# args: basename
# stdout: タグ
# returns: 0 / 1（書式に一致しない、または取り出したタグが不正）
upgrade_db_service_tag_from_dump_name() {
  local name="${1-}"
  [[ "$name" =~ $_UPGRADE_DB_DUMP_NAME_REGEX ]] || return 1
  local tag="${BASH_REMATCH[1]}"
  generate_service_validate_postgres_tag "$tag" || return 1
  echo "$tag"
}

# upgrade_db_service_compose_has_db_targets()
# docker-compose.yml の db サービスに image: 行と db_data のマウント行があるか確認する
# args: workspace_path
# returns: 0 両方あり / 1 いずれかが無い
upgrade_db_service_compose_has_db_targets() {
  local workspace_path="${1:?workspace_path required}"
  local compose="$workspace_path/docker-compose.yml"
  [[ -f "$compose" ]] || return 1
  awk '
    /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { in_db = ($1 == "db:"); next }
    in_db && /^    image:/ { img = 1 }
    in_db && /^      - db_data:/ { mnt = 1 }
    END { exit !(img && mnt) }
  ' "$compose"
}

# upgrade_db_service_rewrite_compose_db()
# docker-compose.yml の db サービスの image: 行と db_data のマウント行だけを書き換える (RDC-REQ-F1502)
# マウント先は、イメージのメジャーバージョンに合わせて compose_renderer_postgres_data_mount が決める。
# args: workspace_path, image（postgres:TAG）
# returns: 0 / 1（db サービス・image 行・db_data のマウント行のいずれかが無い等。ファイルは変更されない）
upgrade_db_service_rewrite_compose_db() {
  local workspace_path="${1:?workspace_path required}"
  local image="${2:?image required}"
  local compose="$workspace_path/docker-compose.yml"

  [[ "$image" == postgres:* ]] || return 1
  generate_service_validate_postgres_tag "${image#postgres:}" || return 1
  local mount
  mount=$(compose_renderer_postgres_data_mount "$image") || return 1
  upgrade_db_service_compose_has_db_targets "$workspace_path" || return 1

  local tmp
  tmp=$(mktemp "${compose}.rdc-upgrade-db.XXXXXX") || return 1
  if ! awk -v image="$image" -v mount="$mount" '
    /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { in_db = ($1 == "db:") }
    in_db && !img_done && /^    image:/ { print "    image: " image; img_done = 1; next }
    in_db && !mnt_done && /^      - db_data:/ { print "      - db_data:" mount; mnt_done = 1; next }
    { print }
    END { exit !(img_done && mnt_done) }
  ' "$compose" > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi

  # 置換後の内容を確認してから元のファイルへ置き換える
  if ! grep -qxF "    image: ${image}" "$tmp" || ! grep -qxF "      - db_data:${mount}" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod --reference="$compose" "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$compose"
}

# upgrade_db_service_confirm_destructive()
# DB データを置き換える操作の確認 (RDC-REQ-F0003A〜F0003C, RDC-REQ-F1507, RDC-REQ-F1512)
# --force で省略。非対話環境で --force が無い場合は確認なしに失敗する。
# args: 表示する説明行...
# returns: 0 続行 / 1 中止
upgrade_db_service_confirm_destructive() {
  if [[ "${RDC_FORCE:-}" == "true" ]]; then
    return 0
  fi

  {
    echo "WARNING: このワークスペースのDBデータを置き換えます。"
    local line
    for line in "$@"; do
      echo "  $line"
    done
  } >&2

  if [[ ! -t 0 ]]; then
    logger_error "upgrade-db in non-interactive mode requires --force flag."
    echo "ERROR: 非対話環境では確認できないため中止しました。続行するには --force を指定してください:" >&2
    echo "  redmine-docker-workspace upgrade-db --force ..." >&2
    return 1
  fi

  read -p "Proceed with upgrade-db? [y/N] " -n 1 -r -e
  echo
  if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    logger_info "upgrade-db cancelled by user."
    echo "中止しました。何も変更していません。" >&2
    return 1
  fi
  return 0
}

# _upgrade_db_service_start_old_db()
# 旧DBコンテナを起動し、接続できるまで待つ
# args: workspace_path
_upgrade_db_service_start_old_db() {
  local workspace_path="${1:?workspace_path required}"
  if [[ "${RDC_ALLOW_MOCK:-}" == "1" ]]; then
    logger_info "Mock: skipping DB container start (RDC_ALLOW_MOCK=1)"
    return 0
  fi
  (cd "$workspace_path" && docker compose up -d db) >/dev/null 2>&1 || {
    echo "ERROR: DBコンテナを起動できませんでした。" >&2
    return 1
  }
  local retries=0
  while ! (cd "$workspace_path" && docker compose exec -T db pg_isready -U redmine -d redmine) >/dev/null 2>&1; do
    ((retries++))
    if [[ $retries -gt 12 ]]; then
      echo "ERROR: DBコンテナが接続を受け付けませんでした。" >&2
      return 1
    fi
    sleep 5
  done
}

# _upgrade_db_service_dump()
# 稼働中の旧DBから pg_dump を取得する (RDC-REQ-F1508)
# args: workspace_path, dump_filename
_upgrade_db_service_dump() {
  local workspace_path="${1:?workspace_path required}"
  local dump_filename="${2:?dump_filename required}"
  if [[ "${RDC_MOCK_UPGRADE_DB_FAIL_STEP:-}" == "dump" ]]; then
    echo "ERROR: pg_dump failed (mock)." >&2
    return 1
  fi
  dbdump_service_dump_from_compose_db "$workspace_path" "$dump_filename"
}

# _upgrade_db_service_restore()
# 新しい空のDBへ dump をリストアする
# args: dump_path, workspace_path
_upgrade_db_service_restore() {
  local dump_path="${1:?dump_path required}"
  local workspace_path="${2:?workspace_path required}"
  if [[ "${RDC_MOCK_UPGRADE_DB_FAIL_STEP:-}" == "restore" ]]; then
    echo "ERROR: dump のリストアに失敗しました (mock)。" >&2
    return 1
  fi
  prepare_db_service_restore_dump "$dump_path" "$workspace_path" "upgrade-db"
}

# _upgrade_db_service_report_irreversible_failure()
# 元のボリュームを削除した後に失敗した場合の案内 (後戻り不可の区間)
# args: dump_path
_upgrade_db_service_report_irreversible_failure() {
  local dump_path="${1:?dump_path required}"
  {
    echo ""
    echo "ERROR: 元のDBボリュームを削除した後に失敗したため、DBは現在使用できません。"
    echo "取得済みの論理バックアップから、以下で復旧できます（dump は削除されていません）:"
    echo "  redmine-docker-workspace upgrade-db --restore ${dump_path}"
  } >&2
  logger_error "upgrade-db failed after DB volume removal. dump: ${dump_path}"
}

# upgrade_db_service_run()
# upgrade-db サブコマンド全体を実行する
# args: argv...
# returns: exit_code
upgrade_db_service_run() {
  # --help は workspace チェックより先に処理する
  local arg
  for arg in "$@"; do
    if [[ "$arg" == "--help" || "$arg" == "-h" ]]; then
      _upgrade_db_service_usage
      return 0
    fi
  done

  local postgres_tag="" restore_path=""
  local tag_given=false restore_given=false
  local args=("$@")
  local i=0
  while [[ $i -lt ${#args[@]} ]]; do
    case "${args[$i]}" in
      --postgres-tag)
        if [[ $((i+1)) -ge ${#args[@]} ]]; then
          echo "ERROR: --postgres-tag requires a TAG value." >&2
          return 1
        fi
        postgres_tag="${args[$((i+1))]}"; tag_given=true; ((i+=2)) ;;
      --postgres-tag=*) postgres_tag="${args[$i]#--postgres-tag=}"; tag_given=true; ((i+=1)) ;;
      --restore)
        if [[ $((i+1)) -ge ${#args[@]} ]]; then
          echo "ERROR: --restore requires a DUMP_PATH value." >&2
          return 1
        fi
        restore_path="${args[$((i+1))]}"; restore_given=true; ((i+=2)) ;;
      --restore=*) restore_path="${args[$i]#--restore=}"; restore_given=true; ((i+=1)) ;;
      -f|--force) export RDC_FORCE=true; ((i+=1)) ;;
      -v|--verbose) export RDC_VERBOSE=true; ((i+=1)) ;;
      *)
        echo "ERROR: Unknown option for upgrade-db: ${args[$i]}" >&2
        echo "Run 'redmine-docker-workspace upgrade-db --help' for usage." >&2
        return 1
        ;;
    esac
  done

  # RDC-REQ-F1511: --restore と --postgres-tag は排他。ちょうど一方の指定が必要
  if [[ "$tag_given" == "true" && "$restore_given" == "true" ]]; then
    echo "ERROR: --restore と --postgres-tag は同時に指定できません。" >&2
    return 1
  fi
  if [[ "$tag_given" == "false" && "$restore_given" == "false" ]]; then
    echo "ERROR: --postgres-tag TAG または --restore DUMP_PATH のいずれかを指定してください。" >&2
    echo "Run 'redmine-docker-workspace upgrade-db --help' for usage." >&2
    return 1
  fi

  if [[ "$tag_given" == "true" ]] && ! generate_service_validate_postgres_tag "$postgres_tag"; then
    echo "ERROR: Invalid --postgres-tag value: '${postgres_tag}'" >&2
    echo "  Expected: starts with the major version number; letters, digits, '_', '.', '-' only (up to 128 chars)." >&2
    echo "  Tags that do not pin the major version (latest, alpine, bookworm, ...) are not accepted." >&2
    echo "  Example:  --postgres-tag 17-alpine" >&2
    return 1
  fi

  local workspace
  workspace=$(state_store_find_workspace_root) || {
    echo "ERROR: Workspace not initialized. Run 'init' to start." >&2
    return 1
  }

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
    echo "ERROR: Workspace is not initialized. Run 'init' to start." >&2
    return 1
  fi

  status_service_check_docker_daemon_reachable || {
    echo "ERROR: Docker デーモンに接続できません。Docker を起動してから再実行してください。" >&2
    return 1
  }

  # RDC-REQ-F1503: generate 未完了
  if [[ "${RDC_STATE_generate_status:-}" != "done" ]]; then
    logger_error "upgrade-db requires a completed generate."
    echo "ERROR: generate has not been completed for this workspace." >&2
    echo "Run: redmine-docker-workspace generate" >&2
    return 1
  fi

  # RDC-REQ-F1504: Redmine コンテナ実行中
  prepare_db_service_ensure_redmine_not_running "$workspace" "upgrade-db" || return 1

  if ! upgrade_db_service_compose_has_db_targets "$workspace"; then
    logger_error "docker-compose.yml has no db image line or db_data mount line."
    echo "ERROR: docker-compose.yml の db サービスに image: 行または db_data のマウント行が見つかりません。" >&2
    echo "  書き換え対象を特定できないため、何も変更せずに中止しました。" >&2
    return 1
  fi

  if [[ "$restore_given" == "true" ]]; then
    _upgrade_db_service_run_restore "$workspace" "$restore_path"
  else
    _upgrade_db_service_run_upgrade "$workspace" "postgres:${postgres_tag}"
  fi
}

# _upgrade_db_service_run_upgrade()
# --postgres-tag による移行 (RDC-REQ-F1502, F1505〜F1509)
# args: workspace, target_image
_upgrade_db_service_run_upgrade() {
  local workspace="${1:?workspace required}"
  local target="${2:?target required}"

  local recorded
  recorded=$(generate_service_recorded_postgres_image)

  # RDC-REQ-F1505: 記録済みと完全一致なら何も変更しない
  if [[ "$recorded" == "$target" ]]; then
    logger_info "upgrade-db: image unchanged (${target})"
    echo "変更不要です。使用中のPostgreSQLイメージは既に ${target} です。何も変更していません。"
    return 0
  fi

  # RDC-REQ-F1506: 引き継ぐべきDBデータが無い（prepare-db 未実施）場合は、タグの更新のみ
  if [[ "${RDC_STATE_import_status:-}" != "done" ]]; then
    upgrade_db_service_rewrite_compose_db "$workspace" "$target" || {
      echo "ERROR: docker-compose.yml を書き換えられませんでした。何も変更していません。" >&2
      return 1
    }
    state_store_save "$workspace" "postgres_image_tag" "$target"
    logger_info "upgrade-db: image tag updated without data migration (${recorded:-none} -> ${target})"
    echo "PostgreSQLイメージを ${target} に更新しました（DBデータの移行は不要でした）。"
    status_service_display_after_subcommand "$workspace"
    return 0
  fi

  # RDC-REQ-F1508: dump のファイル名に旧タグを含める
  if [[ "$recorded" != postgres:* ]] || ! generate_service_validate_postgres_tag "${recorded#postgres:}"; then
    logger_error "Recorded PostgreSQL image is not in the form postgres:TAG: ${recorded}"
    echo "ERROR: 記録済みのPostgreSQLイメージ（${recorded:-なし}）が postgres:TAG の形式ではないため、移行元のタグをdumpのファイル名に使えません。" >&2
    echo "  .rdc_state の postgres_image_tag を確認してください。何も変更していません。" >&2
    return 1
  fi
  local old_tag="${recorded#postgres:}"

  local ts dump_filename dump_path
  ts=$(date +"%Y%m%d-%H%M%S")
  dump_filename="upgrade_db_from_${old_tag}_${ts}.dump"
  dump_path="$workspace/dbdump/$dump_filename"

  # RDC-REQ-F1507: 破壊的操作の確認
  upgrade_db_service_confirm_destructive \
    "移行元: ${recorded}" \
    "移行先: ${target}" \
    "移行前に pg_dump を ${dump_path} へ保存し、DBボリュームを削除して、新しい空のDBへリストアします。" \
    || { logger_info "upgrade-db cancelled."; return 1; }

  _upgrade_db_service_start_old_db "$workspace" || return 1

  if ! _upgrade_db_service_dump "$workspace" "$dump_filename"; then
    rm -f "$dump_path"
    echo "ERROR: 論理バックアップの取得に失敗しました。DBデータは何も変更していません。" >&2
    return 1
  fi

  # ここから元のDBボリュームを削除する。ボリューム削除に成功するまでは何も破壊していない
  prepare_db_service_reset_db_volume "$workspace" || {
    echo "ERROR: 元のDBボリュームを削除できませんでした。DBデータは変更していません。" >&2
    return 1
  }

  # 後戻り不可の区間。以降の失敗は --restore での復旧を案内する
  if ! upgrade_db_service_rewrite_compose_db "$workspace" "$target"; then
    _upgrade_db_service_report_irreversible_failure "$dump_path"
    return 1
  fi
  state_store_save_many "$workspace" \
    "postgres_image_tag=${target}" \
    "migrate_status=pending" \
    "check_status=pending"

  if ! _upgrade_db_service_restore "$dump_path" "$workspace"; then
    _upgrade_db_service_report_irreversible_failure "$dump_path"
    return 1
  fi

  logger_info "upgrade-db completed (${recorded} -> ${target}). dump: ${dump_path}"
  echo "upgrade-db completed: ${recorded} -> ${target}"
  echo "  移行前の論理バックアップ: ${dump_path}"
  echo "  このdumpは自動では削除されません。不要になれば削除してください。"
  echo "  次の手順: docker compose build、migrate、docker compose up -d、check を再実行してください。"
  status_service_display_after_subcommand "$workspace"
  return 0
}

# _upgrade_db_service_run_restore()
# --restore による復元 (RDC-REQ-F1510, F1512)
# args: workspace, dump_path
_upgrade_db_service_run_restore() {
  local workspace="${1:?workspace required}"
  local dump_path="${2-}"

  if [[ -z "$dump_path" || ! -e "$dump_path" ]]; then
    echo "ERROR: Dump file does not exist: ${dump_path}" >&2
    return 1
  fi
  if [[ ! -f "$dump_path" ]]; then
    echo "ERROR: Not a readable regular file: ${dump_path}" >&2
    return 1
  fi
  if [[ ! -r "$dump_path" ]]; then
    echo "ERROR: Cannot read dump file: ${dump_path}" >&2
    return 1
  fi

  local tag
  tag=$(upgrade_db_service_tag_from_dump_name "$(basename "$dump_path")") || {
    echo "ERROR: dump のファイル名から復元先のイメージタグを判別できません: $(basename "$dump_path")" >&2
    echo "  upgrade-db が作成した dump（upgrade_db_from_<タグ>_<YYYYMMDD-HHMMSS>.dump）を指定してください。" >&2
    echo "  何も変更していません。" >&2
    return 1
  }
  local restore_target="postgres:${tag}"

  upgrade_db_service_confirm_destructive \
    "復元元: ${dump_path}" \
    "復元先のイメージ: ${restore_target}" \
    "現在のDBボリュームを削除し、新しい空のDBへ dump をリストアします。" \
    || { logger_info "upgrade-db --restore cancelled."; return 1; }

  prepare_db_service_reset_db_volume "$workspace" || {
    echo "ERROR: 現在のDBボリュームを削除できませんでした。DBデータは変更していません。" >&2
    return 1
  }

  local fail_hint="  同じコマンド（redmine-docker-workspace upgrade-db --restore ${dump_path}）で再実行できます。dump は削除されていません。"
  if ! upgrade_db_service_rewrite_compose_db "$workspace" "$restore_target"; then
    echo "ERROR: docker-compose.yml を書き換えられませんでした。" >&2
    echo "$fail_hint" >&2
    return 1
  fi
  state_store_save_many "$workspace" \
    "postgres_image_tag=${restore_target}" \
    "import_status=done" \
    "migrate_status=pending" \
    "check_status=pending"

  if ! _upgrade_db_service_restore "$dump_path" "$workspace"; then
    echo "ERROR: dump のリストアに失敗しました。" >&2
    echo "$fail_hint" >&2
    logger_error "upgrade-db --restore failed. dump: ${dump_path}"
    return 1
  fi

  logger_info "upgrade-db --restore completed (${restore_target}). dump: ${dump_path}"
  echo "upgrade-db --restore completed: ${restore_target}"
  echo "  復元元: ${dump_path}（自動では削除されません）"
  echo "  次の手順: docker compose build、migrate、docker compose up -d、check を再実行してください。"
  status_service_display_after_subcommand "$workspace"
  return 0
}
