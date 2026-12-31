#!/usr/bin/env bash
# lib/rdc/compose_renderer.bash
# Dockerfile / docker-compose.yml / .env を生成する Domain モジュール
# 根拠要件: RDC-REQ-F0302, RDC-REQ-F0303A, RDC-REQ-F0303B, RDC-REQ-F1301, RDC-REQ-F1308

# 既定のPostgreSQLイメージ（完全な参照）。利用者は generate --postgres-tag でタグを指定できる (RDC-REQ-F1499)
COMPOSE_RENDERER_DEFAULT_POSTGRES_IMAGE="postgres:17-alpine"

# _compose_renderer_redmica_official_eol()
# RedMica の tag が公式イメージ終了バージョン (3.2.0) 以降かどうかを判定する
# 3.2.0 以降は futuremine/redmica を使用する
# args: tag
# returns: 0 if >= 3.2.0 (use futuremine), 1 if < 3.2.0 (use redmica/redmica)
_compose_renderer_redmica_official_eol() {
  local tag="${1:?tag required}"
  local eol="3.2.0"
  # 非 semver タグ (latest 等) は EOL 以降として扱う
  if [[ ! "$tag" =~ ^[0-9]+\.[0-9]+\.[0-9] ]]; then
    return 0
  fi
  local lower
  lower=$(printf '%s\n%s\n' "$eol" "$tag" | sort -V | head -1)
  [[ "$lower" == "$eol" ]]
}

# _compose_renderer_redmine_prefers_futuremine()
# Redmine の tag が futuremine/redmine 優先バージョン (7.0.0) 以降かどうかを判定する
# args: tag
# returns: 0 if >= 7.0.0 or non-semver (use futuremine/redmine), 1 if < 7.0.0 (use redmine:<tag>)
_compose_renderer_redmine_prefers_futuremine() {
  local tag="${1:?tag required}"
  local threshold="7.0.0"
  # 非 semver タグ (latest 等) は futuremine 優先として扱う
  if [[ ! "$tag" =~ ^[0-9]+\.[0-9]+\.[0-9] ]]; then
    return 0
  fi
  local lower
  lower=$(printf '%s\n%s\n' "$threshold" "$tag" | sort -V | head -1)
  [[ "$lower" == "$threshold" ]]
}

# compose_renderer_resolve_image_name()
# product 名から Docker Hub イメージ名を解決する
# RedMica 3.2.0 以降は公式イメージが終了したため futuremine/redmica を使用する
# Redmine 7.0.0 以降は OS 脆弱性対策・pandoc 同梱の futuremine/redmine を優先する (RDC-REQ-F1309)
# args: product, tag
# stdout: image_name (e.g. redmica/redmica:3.1.7, futuremine/redmica:3.2.0, futuremine/redmine:7.0.0)
compose_renderer_resolve_image_name() {
  local product="${1:?product required}"
  local tag="${2:?tag required}"
  case "$product" in
    explicit) echo "$tag" ;;
    redmica)
      if _compose_renderer_redmica_official_eol "$tag"; then
        echo "futuremine/redmica:${tag}"
      else
        echo "redmica/redmica:${tag}"
      fi
      ;;
    redmine)
      if _compose_renderer_redmine_prefers_futuremine "$tag"; then
        echo "futuremine/redmine:${tag}"
      else
        echo "redmine:${tag}"
      fi
      ;;
    *)  echo "${product}:${tag}" ;;
  esac
}

# _compose_renderer_collect_hook_snippet()
# ドロップインディレクトリ内の各ファイルを、ファイル名の昇順に（各ファイルの末尾を改行で終えて）結合して標準出力へ返す
# (RDC-REQ-F1482, RDC-REQ-F1483, RDC-REQ-F1486)
# 対象はディレクトリ直下の通常ファイル（リンク先が通常ファイルのシンボリックリンクを含む）。
# 名前が . で始まるファイル・.bak で終わるファイル・サブディレクトリは対象外。
# 並び順は LC_ALL=C のバイト順。ディレクトリが存在しない・対象ファイルが無い場合は何も出力しない。
# args: dir
_compose_renderer_collect_hook_snippet() {
  local dir="${1:?dir required}"
  [[ -d "$dir" ]] || return 0
  local f
  while IFS= read -r -d '' f; do
    [[ -f "$f" ]] || continue
    cat "$f"
    # 末尾に改行の無いファイルの次のファイルが同じ行に続かないよう、改行を補う
    if [[ -s "$f" && -n "$(tail -c1 "$f")" ]]; then
      printf '\n'
    fi
  done < <(find "$dir" -mindepth 1 -maxdepth 1 ! -name '.*' ! -name '*.bak' -print0 | LC_ALL=C sort -z)
}

# compose_renderer_render_dockerfile()
# Dockerfile 内容を標準出力へ返す
# context env vars: RDC_WORKSPACE_PATH, RDC_PRODUCT, RDC_TARGET_IMAGE_TAG, RDC_DEPLOYMENT_BUILD,
#                   RDC_THEMES_CONTAINER_PATH
compose_renderer_render_dockerfile() {
  local workspace_path="${RDC_WORKSPACE_PATH:-$PWD}"
  local product="${RDC_PRODUCT:-redmine}"
  local tag="${RDC_TARGET_IMAGE_TAG:-latest}"
  local base_image
  base_image=$(compose_renderer_resolve_image_name "$product" "$tag")
  local generate_id="${RDC_GENERATE_ID:-}"
  local deployment_build="${RDC_DEPLOYMENT_BUILD:-false}"
  local themes_container_path="${RDC_THEMES_CONTAINER_PATH:-/usr/src/redmine/themes}"

  # Redmine 6.x系（themes が public/ 配下でない）はビルド時にアセットプリコンパイルが必要 (RDC-REQ-F0303G)
  local needs_precompile=false
  if [[ "$themes_container_path" != */public/themes ]]; then
    needs_precompile=true
  fi

  # カスタムビルドステップ挿入フック (RDC-REQ-F1482, RDC-REQ-F1483)
  # 通常build・deployment build の双方に同じドロップインディレクトリを適用する
  local pre_build_snippet post_build_snippet
  pre_build_snippet=$(_compose_renderer_collect_hook_snippet "$workspace_path/pre_build.d")
  post_build_snippet=$(_compose_renderer_collect_hook_snippet "$workspace_path/post_build.d")

  if [[ "$deployment_build" == "true" ]]; then
    cat <<EOF
FROM ${base_image}
${pre_build_snippet:+
${pre_build_snippet}
}
# Install CJK fonts to prevent garbled characters in Japanese PDF output (RDC-REQ-F0303E)
USER root
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
    fonts-noto-cjk \
    fontconfig && \
    rm -rf /var/lib/apt/lists/* && \
    fc-cache -fv
USER redmine

COPY Gemfile.lock /usr/src/redmine/Gemfile.lock

# bundle install --deployment with Gemfile.lock for reproducible builds (RDC-REQ-F0207)
RUN --mount=type=bind,source=plugins,target=/usr/src/redmine/plugins \
  --mount=type=bind,source=config/database.yml,target=/usr/src/redmine/config/database.yml,readonly \
    bundle config set --local without 'development test' && \
    bundle install --deployment
${post_build_snippet:+
${post_build_snippet}
}
${generate_id:+
LABEL io.github.futuremine-tech.rdc.generate-id="${generate_id}"
}
EOF
  else
    cat <<EOF
FROM ${base_image}
${pre_build_snippet:+
${pre_build_snippet}
}
# Install CJK fonts to prevent garbled characters in Japanese PDF output (RDC-REQ-F0303E)
USER root
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
    fonts-noto-cjk \
    fontconfig && \
    rm -rf /var/lib/apt/lists/* && \
    fc-cache -fv
USER redmine

# bundle install with plugins available at build time (RDC-REQ-F0303A)
# plugins/ and config/database.yml are bind-mounted from build context (workspace root)
# so Gemfile can resolve adapter-specific dependencies (e.g. pg for postgresql).
RUN --mount=type=bind,source=plugins,target=/usr/src/redmine/plugins \
  --mount=type=bind,source=config/database.yml,target=/usr/src/redmine/config/database.yml,readonly \
    bundle config set --local without 'development test' && \
    bundle install
${post_build_snippet:+
${post_build_snippet}
}
${generate_id:+
LABEL io.github.futuremine-tech.rdc.generate-id="${generate_id}"
}
EOF
  fi

  # Redmine 6.x系のみ: テーマを含むアセットをビルド時にプリコンパイルしてイメージに焼き込む (RDC-REQ-F0303G)
  # SECRET_KEY_BASE は build secret 経由で .env の実値を参照（イメージレイヤーには残らない）
  if [[ "$needs_precompile" == "true" ]]; then
    cat <<EOF

# Precompile assets including themes for Redmine 6.x+ (RDC-REQ-F0303G)
# plugins のアセット（CSS/画像等）も同時にプリコンパイル対象へ含めるため bind mount する
ARG RAILS_RELATIVE_URL_ROOT=""
RUN --mount=type=secret,id=secret_key_base,mode=0444 \
    --mount=type=bind,source=themes,target=${themes_container_path} \
    --mount=type=bind,source=plugins,target=/usr/src/redmine/plugins \
    --mount=type=bind,source=config/database.yml,target=/usr/src/redmine/config/database.yml,readonly \
    SECRET_KEY_BASE=\$(cat /run/secrets/secret_key_base) \
    RAILS_ENV=production \
    RAILS_RELATIVE_URL_ROOT="\${RAILS_RELATIVE_URL_ROOT}" \
    bundle exec rake assets:precompile
EOF
  fi
}

# compose_renderer_render_compose()
# docker-compose.yml 内容を標準出力へ返す
# context env vars: RDC_WORKSPACE_PATH, RDC_PRODUCT, RDC_TARGET_IMAGE_TAG,
#                   RDC_REDMINE_BIND (e.g. 127.0.0.1:38080), RDC_PG_PUBLISH_PORT (optional),
#                   RDC_PG_BIND_HOST (default 127.0.0.1; used only when RDC_PG_PUBLISH_PORT is set),
#                   RDC_CONTAINER_GID (generate 実行ユーザーの GID; 未指定時は id -g で取得),
#                   RDC_THEMES_CONTAINER_PATH, RDC_RELATIVE_URL_ROOT,
#                   RDC_EXTRA_CONFIG_MOUNTS (comma-separated config/ 配下の相対ファイル名, optional)
compose_renderer_render_compose() {
  local workspace_path="${RDC_WORKSPACE_PATH:-$PWD}"
  local product="${RDC_PRODUCT:-redmine}"
  local tag="${RDC_TARGET_IMAGE_TAG:-latest}"
  local redmine_bind="${RDC_REDMINE_BIND:-127.0.0.1:38080}"
  local pg_publish_port="${RDC_PG_PUBLISH_PORT:-}"
  # RDC-REQ-F1462: PostgreSQL公開ポートのバインド先ホスト。未指定時はループバック限定
  local pg_bind_host="${RDC_PG_BIND_HOST:-127.0.0.1}"
  local relative_url_root="${RDC_RELATIVE_URL_ROOT:-}"
  # RDC-REQ-F1499: db サービスのイメージ。generate が検証済みの値を RDC_POSTGRES_IMAGE で渡す
  local postgres_image="${RDC_POSTGRES_IMAGE:-$COMPOSE_RENDERER_DEFAULT_POSTGRES_IMAGE}"
  local postgres_data_mount
  postgres_data_mount=$(compose_renderer_postgres_data_mount "$postgres_image") || {
    echo "ERROR: PostgreSQLイメージ ${postgres_image} のメジャーバージョンを決められません。" >&2
    return 1
  }
  local themes_container_path="${RDC_THEMES_CONTAINER_PATH:-/usr/src/redmine/themes}"
  local container_gid="${RDC_CONTAINER_GID:-$(id -g)}"
  local log_stdout="${RDC_LOG_STDOUT:-false}"
  local project_name
  project_name="$(basename "$workspace_path")"

  # Redmine 6.x系（themes が public/ 配下でない）は build secret と args が必要 (RDC-REQ-F0303H)
  local needs_precompile=false
  if [[ "$themes_container_path" != */public/themes ]]; then
    needs_precompile=true
  fi

  # Build postgres ports section
  local pg_ports_section=""
  if [[ -n "$pg_publish_port" ]]; then
    pg_ports_section="    ports:
      - \"${pg_bind_host}:${pg_publish_port}:5432\""
  fi

  # Build environment section (DB password mapping, SECRET_KEY_BASE, optional RAILS_RELATIVE_URL_ROOT)
  local rails_log_to_stdout_value='""'
  [[ "$log_stdout" == "true" ]] && rails_log_to_stdout_value='"true"'
  local env_entries="      REDMINE_DB_POSTGRES: db
      REDMINE_DB_DATABASE: redmine
      REDMINE_DB_USERNAME: redmine
      REDMINE_DB_PASSWORD: \${DB_PASSWORD}
      SECRET_KEY_BASE: \${SECRET_KEY_BASE}
      RAILS_LOG_TO_STDOUT: ${rails_log_to_stdout_value}"
  if [[ -n "$relative_url_root" ]]; then
    env_entries="${env_entries}
      RAILS_RELATIVE_URL_ROOT: \"${relative_url_root}\""
  fi
  local env_section="    environment:
${env_entries}"

  # Build optional Rackup override mount for relative-url-root routing
  local rackup_mount_section=""
  if [[ -n "$relative_url_root" ]]; then
    rackup_mount_section="      - \"${workspace_path}/rdc-config.ru:/usr/src/redmine/config.ru:ro\""
  fi

  # Build optional extra config file mounts (RDC-REQ-F1301)
  local extra_config_mounts="${RDC_EXTRA_CONFIG_MOUNTS:-}"
  local extra_config_mounts_section=""
  if [[ -n "$extra_config_mounts" ]]; then
    local filename
    local IFS=','
    for filename in $extra_config_mounts; do
      extra_config_mounts_section="${extra_config_mounts_section}
      - \"${workspace_path}/config/${filename}:/usr/src/redmine/config/${filename}\""
    done
  fi

  # Build optional build-time args: RAILS_RELATIVE_URL_ROOT for assets:precompile (RDC-REQ-F0303H),
  # and host proxy env var passthrough (RDC-REQ-F1477). Proxy values are rendered as literal ${VAR}
  # references (not resolved here) so `docker compose build` resolves them from its own environment
  # at build time, not from generate's environment.
  local build_args_entries=""
  if [[ "$needs_precompile" == "true" ]]; then
    build_args_entries="${build_args_entries}
        RAILS_RELATIVE_URL_ROOT: \"${relative_url_root}\""
  fi
  if [[ -n "${HTTP_PROXY:-}" ]]; then
    build_args_entries="${build_args_entries}
        HTTP_PROXY: \${HTTP_PROXY}"
  fi
  if [[ -n "${HTTPS_PROXY:-}" ]]; then
    build_args_entries="${build_args_entries}
        HTTPS_PROXY: \${HTTPS_PROXY}"
  fi
  if [[ -n "${http_proxy:-}" ]]; then
    build_args_entries="${build_args_entries}
        http_proxy: \${http_proxy}"
  fi
  if [[ -n "${https_proxy:-}" ]]; then
    build_args_entries="${build_args_entries}
        https_proxy: \${https_proxy}"
  fi
  local build_args_section=""
  if [[ -n "$build_args_entries" ]]; then
    build_args_section="      args:${build_args_entries}"
  fi

  # Build optional build secret for SECRET_KEY_BASE at assets:precompile time (RDC-REQ-F0303H)
  local build_secrets_section=""
  local top_level_secrets_section=""
  if [[ "$needs_precompile" == "true" ]]; then
    build_secrets_section="      secrets:
        - secret_key_base"
    top_level_secrets_section="
secrets:
  secret_key_base:
    environment: SECRET_KEY_BASE"
  fi

  cat <<EOF
services:
  redmine:
    build:
      context: .
      dockerfile: Dockerfile
${build_args_section:+${build_args_section}
}${build_secrets_section:+${build_secrets_section}
}    image: ${project_name}-redmine
    user: "999:${container_gid}"
    env_file: .env
${env_section}
    ports:
      - "${redmine_bind}:3000"
    volumes:
      - "${workspace_path}/plugins:/usr/src/redmine/plugins"
      - "${workspace_path}/files:/usr/src/redmine/files"
      - "${workspace_path}/log:/usr/src/redmine/log"
      - "${workspace_path}/tmp:/usr/src/redmine/tmp"
      - "${workspace_path}/themes:${themes_container_path}"
      - "${workspace_path}/config/configuration.yml:/usr/src/redmine/config/configuration.yml"
      - "${workspace_path}/config/database.yml:/usr/src/redmine/config/database.yml"
      - "${workspace_path}/config/additional_environment.rb:/usr/src/redmine/config/additional_environment.rb"${extra_config_mounts_section}
${rackup_mount_section:+${rackup_mount_section}
}    labels:
      io.github.futuremine-tech.rdc.workspace-path: "${workspace_path}"
    depends_on:
      - db
    restart: unless-stopped
  db:
    image: ${postgres_image}
    env_file: .env
    environment:
      POSTGRES_DB: redmine
      POSTGRES_USER: redmine
      POSTGRES_PASSWORD: \${DB_PASSWORD}
${pg_ports_section:+${pg_ports_section}
}    volumes:
      - db_data:${postgres_data_mount}
    restart: unless-stopped

volumes:
  db_data:
${top_level_secrets_section}
EOF
}

# compose_renderer_render_rackup()
# relative-url-root 用の Rackup 設定を標準出力へ返す
# context env vars: RDC_RELATIVE_URL_ROOT
compose_renderer_render_rackup() {
  local relative_url_root="${RDC_RELATIVE_URL_ROOT:-}"

  cat <<EOF
# This file is generated by redmine-docker-workspace.
require_relative 'config/environment'

relative_url = ENV.fetch('RAILS_RELATIVE_URL_ROOT', '').strip
if relative_url.empty?
  run Rails.application
else
  map relative_url do
    run Rails.application
  end
end
EOF
}

# compose_renderer_postgres_data_mount()
# PostgreSQLイメージ（postgres:TAG）のデータボリュームのマウント先を標準出力へ出す (RDC-REQ-F1499)
# 公式イメージはメジャーバージョン18以降でデータの保存先が /var/lib/postgresql/<メジャー>/docker に変わり、
# /var/lib/postgresql/data にマウントすると起動に失敗するため、メジャーバージョンで切り替える。
# メジャーバージョンはタグ先頭の連続する数字を10進数として読んで決める（08 は 8）。
# args: image（例: postgres:18-alpine）
# stdout: /var/lib/postgresql/data（17以下） または /var/lib/postgresql（18以上）
# returns: 0 / 1（タグ先頭が数字でなくメジャーバージョンを決められない）
compose_renderer_postgres_data_mount() {
  local image="${1-}"
  local tag="${image#postgres:}"
  [[ "$image" == postgres:* && "$tag" =~ ^([0-9]+) ]] || return 1
  local major="${BASH_REMATCH[1]}"
  if (( 10#$major >= 18 )); then
    echo "/var/lib/postgresql"
  else
    echo "/var/lib/postgresql/data"
  fi
}
