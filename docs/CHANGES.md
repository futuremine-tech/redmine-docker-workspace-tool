# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.9.9] - 2027-01-01

### Added

- New `upgrade-db` subcommand. It switches the PostgreSQL image of a workspace safely via a dump, and `--restore` brings the previous database back from the dump. See [Subcommand Reference](../docs/REFERENCE.md#upgrade-db--upgrade-the-postgresql-image).
- `generate --postgres-tag TAG` specifies the PostgreSQL image tag of the `db` service (default: `17-alpine`). See [Subcommand Reference](../docs/REFERENCE.md#generate--generate-docker-configuration).

### Changed

- **Incompatible change**: `generate` now records the PostgreSQL image tag and fails if it differs from the recorded one. A workspace with no record is treated as `postgres:14-alpine`; to keep its current database, pass `--postgres-tag 14-alpine`. To change the database image, use `upgrade-db`.

## [0.9.8g] - 2026-12-20

### Added

- New `regenerate` subcommand. It regenerates only the `Dockerfile`, keeping the settings saved by the last `generate` (`--bind-port`, `--relative-url-root`, `--extra-config-mount`, `--deployment`, `--log-stdout`, etc.), so changes in `pre_build.d/` / `post_build.d/` can be applied without re-running `generate`. Unlike re-running `generate`, it doesn't re-detect the port, reset `--deployment`/`--log-stdout`, reset the `migrate`/`check` steps, or ask for confirmation, and it doesn't touch any generated file other than `Dockerfile`. See [Subcommand Reference](../docs/REFERENCE.md#regenerate--regenerate-the-dockerfile-only).
- `status --json` now has a `plugins` field listing the plugins under `plugins/`, in the same format as `plugins` in `info --json` (`name`, `source`, `ref`, `version`; `null` for untracked plugins). See [Machine-Readable Reference](../docs/REFERENCE-JSON.md).

## [0.9.8f] - 2026-12-19

### Added

- `generate` now also inserts the contents of an optional `post_build.d/` directory in the workspace root into the generated Dockerfile, right after `bundle install` and before asset precompilation, for steps that need the installed gems (e.g. a Rails generator task that a plugin requires). See [Subcommand Reference](../docs/REFERENCE.md#generate--generate-docker-configuration).

### Changed

- **Incompatible change**: the custom build step files `pre_build.dockerfile` and `pre_build.deployment.dockerfile` are replaced by the drop-in directory `pre_build.d/`. Every regular file directly inside it is inserted right after the `FROM` line, concatenated in ascending file-name order, so you can keep one file per plugin or purpose. Files whose names start with `.` or end with `.bak`, and subdirectories, are ignored. The old files are no longer read and there is no automatic migration: if you use them, move their contents into a file under `pre_build.d/` (e.g. `pre_build.d/10-internal-ca`). `pre_build.d/` and `post_build.d/` apply to normal and `--deployment` builds alike, so content that was only in `pre_build.dockerfile` is now also built into deployment images; remove such files from the directory before a deployment build if that is not what you want.

### Fixed

- `add-plugin --force` now re-clones a plugin even when the specified URL and ref match the recorded ones. Previously it exited with "Nothing to do" in this case, so a plugin added without `--ref` could not be refreshed to the latest content, and a plugin added before version recording was introduced could not have its version recorded without removing and re-adding it. Without `--force`, the behavior is unchanged.

## [0.9.8e] - 2026-12-17

### Added

- `add-plugin` now records the version of the cloned plugin (the tag matching the commit, or the short commit hash if there is none), and `status`/`info` show it as `[version: ...]`. Each entry in `plugins` in `info --json` also has a `version` field (`null` if not recorded). To record the version for an already added plugin, run `add-plugin --force` again.

### Fixed

- `info --json` now escapes string values. Previously, a value containing `"` or `\` could produce invalid JSON.

## [0.9.8d] - 2026-12-15

### Fixed

- `info`'s DB container runtime state (`db_state`/`db_started_at`) no longer depends on the redmine container's own runtime state. Previously, when the redmine container was stopped, `info` reported the DB container as `stopped` even if it was actually running; and when the gate container was running but the DB-specific container wasn't found, `info` incorrectly reported `running`. Both are now determined solely from the DB service's own container.
- `check` now follows HTTP redirects (e.g. the 302 a Redmine instance with `login_required` enabled sends to `/login`) before validating the response, so such instances no longer fail `check` even though they're actually up.
- `prepare-db --import-from`'s `psql` fallback (used when `pg_restore` fails on the given dump) no longer silently swallows per-statement errors. When some statements fail while the overall import still completes, a WARNING now reports the error count and content so a partial import isn't mistaken for a clean one.

## [0.9.8c] - 2026-12-13

### Fixed

- `remove-plugin`'s reverse-migration step now calls the correct rake task (`redmine:plugins:migrate`, previously mistakenly singular `redmine:plugin:migrate`) and passes `VERSION=0`, `NAME=...`, and `RAILS_ENV=production` as separate arguments rather than one combined string, so the plugin's migrations actually run in reverse instead of silently failing to invoke the task.
- `add-plugin --force` now actually replaces a plugin directory that RDC adopted without a sidecar file (i.e. one that was placed manually and only recorded via metadata, not cloned by RDC) — deleting it and re-cloning from the given URL/ref, consistent with `--force`'s existing behavior for other plugin states. Previously `--force` had no effect in this case. Without `--force`, adopting such a plugin now also prints a note that `--force` can be used to replace its contents instead.

## [0.9.8b] - 2026-12-11

### Added

- `generate` now passes through the host's proxy environment variables (`HTTP_PROXY`, `HTTPS_PROXY`, `http_proxy`, `https_proxy`) as `${VAR}` references in the generated `docker-compose.yml`'s `build.args`, so `docker compose build` resolves them from its own environment at build time. See [Subcommand Reference](../docs/REFERENCE.md#generate--generate-docker-configuration).

### Fixed

- Commands that update `.env`/`.rdc_state` via a temporary file no longer fail under `set -e` when there is nothing to remove from the existing file. This also confirms that an exported `TMPDIR` is honored for these temporary files, for hosts where the default `/tmp` isn't writable. See [Troubleshooting](../docs/REFERENCE.md#temporary-file-permission-errors).

## [0.9.8a] - 2026-12-09

### Added

- `generate` now inserts the contents of a workspace-root `pre_build.dockerfile` (or `pre_build.deployment.dockerfile` for `--deployment` builds) right after `FROM` in the generated Dockerfile, for custom build steps your image needs before `apt-get`/`bundle install` (e.g. trusting an additional CA certificate behind a TLS-inspecting proxy). Neither file is required; absent, `generate`'s output is unchanged. After inserting, `generate` validates the resulting Dockerfile with `docker buildx build --check` (requires Buildx 0.15.0+; older Buildx just skips this check with a warning, `generate` doesn't fail because of it). See [Subcommand Reference](../docs/REFERENCE.md#generate--generate-docker-configuration).

## [0.9.8] - 2026-12-05

### Added

- `info` (human-readable and `--json`) now also reports: the Ruby version detected from the base image (`ruby_version`), the list of installed plugins with tracked origin URL/ref when available (`plugins`), the DB service container's runtime state independent of the redmine container (`runtime.db`), and DB connection info — host and port only; database name, username, and password are deliberately not reported, to avoid handing out authentication hints when the port is published (`db_connection`).
- `generate`'s new `--db-bind-host HOST` option sets the bind host for the PostgreSQL published port (only meaningful together with `--db-publish-port`). Default: `127.0.0.1` (loopback only).

### Changed

- **Breaking**: `generate`'s `--db-publish-port` now binds to `127.0.0.1` by default instead of all network interfaces (`0.0.0.0`), matching `--bind-host`'s existing loopback-only default for Redmine. If you were relying on the previous all-interfaces behavior (e.g. LAN access to PostgreSQL), pass `--db-bind-host 0.0.0.0` explicitly to restore it.

## [0.9.7] - 2026-09-02

### Added

- New `auto` subcommand: runs `init`, `generate`, `prepare-db`, `docker compose build`, `migrate`, `docker compose up -d`, and `check` in sequence as a single command, for new-generation-mode workspaces. Supports `--add-plugin URL[#ref]` (repeatable) to install plugins before the build step. Generates `DB_PASSWORD` automatically instead of prompting. Refuses to run twice concurrently on the same workspace (`.rdc_auto.lock`); while it's running, `init`/`generate`/`prepare-db`/`migrate`/`check` also refuse to run against that workspace directly. See the [Subcommand Reference](../docs/REFERENCE.md#auto--build-a-new-workspace-in-one-command).
- `status --json`: the same step/progress information as the human-readable `status` output, as JSON. Includes a `url` field (the Redmine access URL, once `generate` has completed) independent of whether Redmine is currently running.
- `init --list --json` / `init --list-all --json`: the same tag listing as JSON, for populating a version picker before `auto`/`init`.
- New [Machine-Readable Reference](../docs/REFERENCE-JSON.md) documenting the `--json` output of `info`, `status`, and `init --list`/`--list-all`.
- `generate`'s automatic port selection (when `--bind-port` is omitted) now also avoids ports already reserved by sibling workspace directories (recorded in their `.rdc_state`), even if those workspaces' containers aren't currently running — not just ports currently in use on the host.
- `info`, `status`, and `check`'s verification manifest now include `base_image_tag` — the full reference of the base image actually used (e.g. `futuremine/redmine:7.0.0`), resolved the same way regardless of which input mode (`--redmine`/`--redmica`/`--base-image`) created the workspace.

### Changed

- `auto`'s `--add-plugin` now runs after `generate` instead of before it (there was never a technical requirement for the previous order; this only matters if you were relying on the exact internal sequencing).
- `info`'s `--json` and human-readable output no longer include `target_image_tag`; use the new `base_image_tag` field instead. `status`'s human-readable output now shows the same `base_image_tag`-based `image:` line regardless of input mode (previously `--base-image` workspaces showed a distinct `image: ... (explicit)` form). The verification manifest's `target` field is now `base_image_tag` instead of `<product>:<target_image_tag>`.

### Fixed

- `status` (and `status --json`) no longer reports "All steps complete" / a running Redmine when every pipeline step is `done` but the Redmine container isn't currently running (e.g. after `docker compose down`). It now prompts `docker compose up -d` in that case, matching what `external.compose_runtime` already showed.
- `--base-image` workspaces no longer report the underlying Redmine version instead of the actual RedMica version (or vice versa) in `redmine_version`; `info`'s `product` field is now populated for `--base-image` workspaces too instead of staying blank.

## [0.9.5] - 2026-08-27

### Fixed

- Fixed the Redmine 6.x `assets:precompile` build step not bind mounting `plugins`, so plugin assets (CSS, images, etc.) were silently excluded from the compiled output. Plugins such as View Customize would then fail at runtime with `ActionController::RoutingError (No route matches [GET] "/assets/plugin_assets/<plugin>/...")`. The generated Dockerfile now bind mounts `plugins` into this step, matching the `bundle install` step.

## [0.9.4] - 2026-08-22

### Added

- New `info` subcommand: outputs a read-only, machine-readable snapshot of workspace state (product, image, bind address, pipeline step status, verification summary, container runtime state) as text or JSON (`--json`), for external tooling.
- `generate` now detects the actual Redmine/RedMica version from inside the pulled base image and reports it via `info`, so a moving tag like `latest` still shows the real version.
- Rootless Docker support: workspace files use group ID 0 when a rootless Docker daemon is detected.
- Docker-unreachable handling is now consistent across subcommands: `info` and other Docker-independent commands still work when Docker is unreachable.

### Fixed

- The verification manifest's digest field was actually a copy of the target image tag, not a real Docker image digest. It's now the actual base image digest, renamed to `base_image_digest`.

## [0.9.3] - 2026-08-12

### Added

- `--redmine TAG` now automatically selects the image repository based on the tag version: `7.0.0` and later (and non-semver tags such as `latest`) use `futuremine/redmine:TAG`, which applies OS package security patches and bundles Pandoc (required for Redmine 7.0+'s attachment preview feature). Tags below `7.0.0` continue to use the official `redmine:TAG`. To force the official image regardless of version, use `--base-image redmine:TAG` instead. If the resolved `futuremine/redmine:TAG` isn't available, `generate` fails with a hint to re-run with `--base-image` (no automatic fallback).
- `init --list` now shows `futuremine/redmine` tags (`>= 7.0.0`) alongside the official `redmine` tags (`< 7.0.0`), matching the new selection behavior. `init --list-all` shows the full tag set from both repositories without this version filtering.

## [0.9.2] - 2026-08-12

### Fixed

- Fixed the Redmine 6.x `assets:precompile` build step (introduced in 0.9.1) failing with `Permission denied` when reading the `secret_key_base` build secret. The generated Dockerfile now mounts the secret with `mode=0444` so the non-root `redmine` user can read it.
- Fixed the same `assets:precompile` step aborting with `Please configure your config/database.yml first`. The generated Dockerfile now bind mounts `config/database.yml` into this step, matching the `bundle install` step.

## [0.9.1] - 2026-08-12

### Added

- `--extra-config-mount FILENAME` option for `generate`: bind mounts `config/FILENAME` into the container at `/usr/src/redmine/config/FILENAME` (repeatable). Intended for plugin-specific config files that Redmine core doesn't ship an example for (e.g. `config/queue.yml` for the `redmine_solid_queue` plugin).
- `generate` now always bind mounts `config/additional_environment.rb` into the container, alongside `configuration.yml` and `database.yml` — no option needed. If the file doesn't already exist in the workspace, it is scaffolded from the image's `additional_environment.rb.example` (all-comment, safe no-op default); an existing file is never overwritten.
- Automatic theme asset precompilation for Redmine 6.x: when the theme container path is not under `public/themes/`, the generated Dockerfile now runs `assets:precompile` during `docker compose build`. `SECRET_KEY_BASE` is read from `.env` via a Docker build secret and is never stored in image layers. `status` now lists installed themes and prompts a rebuild after theme changes on 6.x.

### Fixed

- Fixed a build failure (`bundle install` exiting with code 15) on Bundler 4.x, which removed the `--without` command-line flag. The generated Dockerfile now uses `bundle config set --local without '...'` before `bundle install`.
