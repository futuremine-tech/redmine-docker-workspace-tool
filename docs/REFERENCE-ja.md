# サブコマンドリファレンス

## グローバルオプション

```
redmine-docker-workspace [--force] [--verbose] <subcommand> [...]
```

| オプション | 説明 |
|-----------|------|
| `-f`, `--force` | 破壊的操作の確認プロンプトをスキップ |
| `-v`, `--verbose` | デバッグ出力を有効化 |
| `-V`, `--version` | バージョン情報を表示 |
| `-h`, `--help` | ヘルプを表示 |

大半のサブコマンド（`dbdump`・`prepare-db`・`upgrade-db`・`migrate`・`export-gemfile-lock`・`status`・`auto`）はDockerデーモンが起動していることを前提とし、疎通できない場合は即座にエラー終了します（`init`・`check`・`add-plugin`はDockerを使わないため対象外）。`clean`・`remove-plugin`は削除処理自体はDocker非依存ですが、Redmineが起動中でないかを確認できないため、詳細は各コマンドの節を参照してください。`info`もDockerを前提とせず、コンテナ稼働状態の取得のみベストエフォートで試み、疎通不可時は「不明」として扱います（詳細は該当節を参照）。

`auto`が対象ワークスペースへ実行中の間は、`init`・`generate`・`regenerate`・`prepare-db`・`upgrade-db`・`migrate`・`check`はいずれもその同一ワークスペースへの実行を拒否します（別のワークスペースには影響しません）。詳細は[`auto`](#auto--ワンコマンドで新規ワークスペースを構築)を参照してください。

`info`・`status`・`init --list`/`--list-all`の`--json`出力については、[機械可読リファレンス](REFERENCE-JSON-ja.md)を参照してください。

---

## `auto` — ワンコマンドで新規ワークスペースを構築

```
redmine-docker-workspace auto (--redmine TAG | --redmica TAG | --base-image IMAGE_REF) (--fresh-db | --import-from PATH) [options]
```

`init`・`generate`・`prepare-db`・`docker compose build`・`migrate`・`docker compose up -d`・`check`を順に、1つのコマンドで一気通貫実行します。

**対象範囲**: 新規生成モード相当の入力のみ。Passenger入力モード・既存ワークスペース入力モードは`auto`では対応していません。これらは個別のサブコマンド（`init --mode passenger`または`init --mode workspace`から開始）を使用してください。

| オプション | 説明 |
|-----------|------|
| `--redmine TAG` | 目標Redmineイメージタグ（`--redmine`/`--redmica`/`--base-image`のいずれか1つが必須） |
| `--redmica TAG` | 目標RedMicaイメージタグ |
| `--base-image IMAGE_REF` | 目標ベースイメージ |
| `--target PATH` | ワークスペースディレクトリ（省略時: [`init`](#init--ワークスペース初期化)と同じ既定動作） |
| `--fresh-db` | 空のDBを作成（`--fresh-db`/`--import-from`のいずれか1つが必須） |
| `--import-from PATH` | 指定したダンプファイルから復元 |
| `--relative-url-root PATH` | サブディレクトリ運用パス（例: `/redmine`）、`generate`へそのまま引き継ぎ |
| `--bind-port PORT` | Redmineホスト公開ポート（既定: 自動検出）、`generate`へそのまま引き継ぎ |
| `--lang LANG` | 初期データ読み込み時の言語（既定: `ja`）、`migrate`へそのまま引き継ぎ |
| `--add-plugin URL[#ref]` | ビルド前にプラグインを追加（複数回指定可 — 複数プラグインには複数回指定） |

`--add-plugin`はgit URLをそのまま指定するか、`URL#ref`形式でタグ・ブランチを固定できます（例: `--add-plugin https://github.com/example/redmine_agile.git#v1.6.0`）。`#ref`を省略した場合はリポジトリの既定ブランチを取得するため、後日`auto`を再実行すると、プラグインリポジトリが更新されていれば異なるコミットが入る可能性があります。これは[`add-plugin`](#add-plugin--プラグイン追加)の`URL --ref REF`の簡略形であり、`--name`/`--force`オプションは`auto`からは指定できません。

いずれかのステップが失敗した場合、`auto`は直ちに停止し、どのステップがなぜ失敗したかを報告し、それ以上進みません。完了済みのステップは`.rdc_state`に記録されたままなので、`status`で状況を確認し、個別のサブコマンドで再実行するかを判断できます。自動的な再開機能はありません。最初からやり直すには、`clean`を実行してから`auto`を再実行してください。

`auto`は同一ワークスペースへの多重実行を拒否します。実行中はPIDロックファイル（`.rdc_auto.lock`）を保持し、完了時（成功・失敗いずれも）に自動的に解放します。`auto`が途中で強制終了された場合（Ctrl-C、`kill`等）、ロックファイルが残ることがあります — 再実行前に`clean`を実行して削除してください。

`auto`は常に自身でランダムな`DB_PASSWORD`を生成し、対話的な入力を求めることはありません（端末から直接`generate`を実行した場合とは異なり、`DB_PASSWORD`が他の方法で決定できない場合に対話入力を求めることがあります）。

---

## `init` — ワークスペース初期化

```
redmine-docker-workspace init --target PATH [--mode <passenger|workspace|new>] [options]
```

| オプション | 説明 |
|-----------|------|
| `--target PATH` | ワークスペースディレクトリ（必須） |
| `--mode MODE` | 入力モード（省略時: `new`） |
| `--redmine TAG` | Redmine イメージタグ |
| `--redmica TAG` | RedMica イメージタグ |
| `--base-image REPO:TAG` | 任意のベースイメージ（new モードのみ） |
| `--redmine-root PATH` | Redmine ルートディレクトリ（passenger モード） |
| `--apache-config-dir PATH` | Apache 設定ディレクトリ（passenger モード） |
| `--source PATH` | 移行元ワークスペース（workspace モード） |
| `--list` | 対応イメージ一覧を表示して終了（`x.y.z` 形式のみ、`--target` 不要） |
| `--list-all` | 対応イメージ一覧を表示して終了（派生タグ含む全件、`--target` 不要） |
| `--json` | `--list`/`--list-all`と併用時、一覧をJSON形式で出力 — [機械可読リファレンス](REFERENCE-JSON-ja.md)参照 |

`--redmine TAG` はタグのバージョンに応じて使用するイメージリポジトリを自動選択する。`7.0.0`
以降（および`latest`等の非セマンティックバージョンタグ）は、OSパッケージの脆弱性対策と
Pandoc同梱（Redmine 7.0以降の添付ファイルプレビュー機能に必要）を施した`futuremine/redmine:TAG`
を使用し、`7.0.0`未満は公式の`redmine:TAG`を使用する。バージョンに関わらず公式イメージを
使いたい場合は、代わりに`--base-image redmine:TAG`を指定すればこの自動選択を回避できる。
解決された`futuremine/redmine:TAG`が取得できない場合（このタグ群はオンデマンドでビルドされて
おり、まだ全リリースを網羅しているとは限らない）、`generate`は`--base-image`での再実行を
案内して失敗する。`--redmica TAG`も同様に、`3.2.0`未満は`redmica/redmica:TAG`、`3.2.0`以降
（公式イメージがそのバージョンでタグ提供を終了したため）は`futuremine/redmica:TAG`を選択する。

---

## `generate` — Docker 設定生成

```
redmine-docker-workspace generate [options]
```

Dockerfile、docker-compose.yml、.env などを生成します。

**ビルド時のプロキシ。** ビルドに必要なプロキシ変数を `generate` の実行前にエクスポートしてください。`generate` は、空でない `HTTP_PROXY`、`HTTPS_PROXY`、`http_proxy`、`https_proxy` それぞれについて、`${HTTP_PROXY}` のような参照を `docker-compose.yml` の `build.args` に追加します。`docker compose build` の実行時も変数をエクスポートしておくと、Compose が値を解決します。

| オプション | 説明 |
|-----------|------|
| `--bind-host HOST` | Redmine バインドホスト（既定: 127.0.0.1） |
| `--bind-port PORT` | Redmine ホスト公開ポート（既定: 自動検出 — 下記参照） |
| `--db-publish-port PORT` | PostgreSQL をホストへ公開するポート（既定: ホスト非公開・Docker ネットワーク内のコンテナ間のみ接続可） |
| `--db-bind-host HOST` | PostgreSQL 公開ポートのバインドホスト（`--db-publish-port` 指定時のみ意味を持つ）。既定: `127.0.0.1`（ループバック限定） |
| `--postgres-tag TAG` | `db` サービスの PostgreSQL イメージタグ（リポジトリは `postgres` 固定）。既定: `17-alpine`。TAG は先頭がメジャーバージョンの数字であること。`latest`・`alpine`・`bookworm` 等はメジャーバージョンを固定しないため拒否される。データボリュームのマウント先は、メジャーバージョン17以下は `/var/lib/postgresql/data`、18以上は `/var/lib/postgresql`。採用したイメージは `.rdc_state` の `postgres_image_tag` に記録される。記録済みのイメージと異なる場合は、既存のDBデータを引き継げない可能性があるため、入力モードによらず `generate` が失敗する。本オプション導入前に generate 済みで記録のないワークスペースは `postgres:14-alpine` とみなす。現在のDBイメージを維持するには、記録済みのタグを指定する（例: `--postgres-tag 14-alpine`）。DBイメージを変更するには [`upgrade-db`](#upgrade-db--postgresql-イメージのアップグレード) を使う |
| `--relative-url-root PATH` | サブディレクトリ運用パス（例: `/redmine`） |
| `--extra-config-mount FILENAME` | `config/FILENAME` をコンテナ内 `/usr/src/redmine/config/FILENAME` へ bind mount する（複数回指定可）。`FILENAME` は `config/` 配下の相対パス（`..` 不可、先頭 `/` 不可）で、ワークスペースに事前にファイルが存在している必要がある |
| `--deployment` | ワークスペースルートの `Gemfile.lock` を使って `bundle install --deployment` を実行する（再現性のあるビルド） |
| `--log-stdout` | Redmine のログを STDOUT へ出力する（`docker compose logs redmine` で参照）。未指定時は `log/production.log` へファイル出力 |

`--deployment` を指定すると、生成される Dockerfile には `COPY Gemfile.lock` と `bundle install --deployment` が含まれます。ワークスペースルートに `Gemfile.lock` がない場合はエラーになります。先に [`export-gemfile-lock`](#export-gemfile-lock--gemfilelock-の取り出し) でイメージからファイルを取り出してください。

`--deployment` なしで再実行すると、通常の `bundle install` に戻ります（`.rdc_state` の `deployment_build` が `false` に更新され、`docker compose build` で反映されます）。

`--extra-config-mount` は bind mount の配線のみを行い、ファイル内容の生成・雛形提供は行いません。Redmine core が `.example` を同梱しない、プラグイン固有の追加configファイル（例: `redmine_solid_queue` プラグインの `config/queue.yml`）向けの仕組みです。`generate` 実行前に `config/` 配下へファイルを作成しておいてください。

`generate` は `config/additional_environment.rb` も、`configuration.yml`・`database.yml` と同様にオプション指定不要で常時bind mountします。このファイルはRedmine公式が用意するRails initializerカスタマイズ用の拡張ポイントです（生成される `config/additional_environment.rb.example` 内のコメント参照。例: `config.active_job.queue_adapter = :inline`）。`config/additional_environment.rb` が未存在の場合、`generate` はイメージ内の `additional_environment.rb.example`（全行コメントのみで安全な既定値）からscaffoldします。既存ファイルは上書きしません。

**ビルド時カスタムステップ（`pre_build.d/` / `post_build.d/`）**: `generate` は、ワークスペースルートにある任意の2つのドロップインディレクトリの内容を、生成するDockerfileへ挿入します。どちらも通常buildと `--deployment` build の両方に適用されます。

| ディレクトリ | 挿入位置 | 主な用途 |
| --- | --- | --- |
| `pre_build.d/` | `FROM` 行の直後、他のどのビルドステップより前 | 追加のCA証明書の信頼、ネイティブ拡張gemのビルドに必要なパッケージの導入 |
| `post_build.d/` | `bundle install` の直後、アセットプリコンパイルより前 | インストール済みのgemを前提とする処理（プラグインが要求するRailsのジェネレータ系タスク等） |

ディレクトリ直下の通常ファイルがすべて、ファイル名の昇順（バイト順）に結合されて挿入されます。プラグインや目的ごとにファイルを分け（例: `10-internal-ca`・`20-redmine_dmsf`）、不要になったファイルだけを削除する運用ができます。名前が `.` で始まるファイル、`.bak` で終わるファイル、サブディレクトリ（中身を含む）は無視されます。どちらのディレクトリも必須ではなく、存在しない・空の場合は何も挿入されず `generate` の出力は変わりません。`generate` はディレクトリの作成も内容の生成もしません — ワークスペースルートに自分で作成してください。従来の単一ファイル形式（`pre_build.dockerfile` / `pre_build.deployment.dockerfile`）は読み込まれなくなったため、内容を `pre_build.d/` へ移してください。

これらのディレクトリの変更を、`generate` を再実行せずに生成済みのワークスペースへ反映するには、[`regenerate`](#regenerate--dockerfile-のみ再生成) を使います。

同じディレクトリが `--deployment` build にも適用されるため、その中身（社内プロキシ専用のCA証明書等）はdeployment用のイメージにも組み込まれます。意図しない場合は、deployment buildの前に該当ファイルをディレクトリから取り除いてください。

`pre_build.d/` の最も典型的な用途は、SSL/TLSインスペクションを行うプロキシ環境でのCA証明書の追加信頼です（コンテナはホストの信頼ストアを継承しないため）:

```dockerfile
# pre_build.d/10-internal-ca
COPY internal-ca.crt /usr/local/share/ca-certificates/internal-ca.crt
RUN update-ca-certificates
```

挿入したステップが使えるものについての注意:

- `pre_build.d/` のステップは、ベースイメージの既定ユーザーで実行されます。`apt-get` 等で `root` が必要な場合は、`USER root` を自分で書き、その後で元のユーザーへ戻してください。
- `post_build.d/` のステップは `USER redmine` で実行されます。
- `plugins/` と `config/database.yml` は、生成されるビルドステップでのみbind mountされ、イメージには含まれません。`post_build.d/` のステップがこれらを必要とする場合は、生成される `bundle install` のステップと同様に、自分で `RUN --mount=type=bind,...` を書いてください。

```dockerfile
# post_build.d/10-example（プラグインの要求に合わせて調整してください）
RUN --mount=type=bind,source=config/database.yml,target=/usr/src/redmine/config/database.yml,readonly \
    bin/rails active_storage:install
```

スニペット挿入後、`generate` は`docker compose build`の実行前に`docker buildx build --check`で生成したDockerfileの構文を検証します。これにより、壊れたスニペットは分かりにくいビルド失敗ではなく、generate時点の明確なエラーとして検出されます。この検証には**Docker Buildx 0.15.0以降**が必要です（`--check`フラグはそれより前のバージョンには存在しません）。導入済みのBuildxがそれより古い場合、`generate`はこれを検出し、警告を表示して検証をスキップした上で通常通り続行します — `--check`が使えないことを理由に`generate`自体が失敗することはありません。バージョンの確認と、必要な場合のアップグレード方法:

```bash
docker buildx version
```

- OSのパッケージマネージャに新しい`docker-buildx-plugin`（または相当のパッケージ）があれば、それを更新するのが最も簡単です。例: `sudo apt-get install --only-upgrade docker-buildx-plugin`（Debian/Ubuntu）、`sudo dnf upgrade docker-buildx-plugin`（Fedora/RHEL/Rocky）。
- ディストリビューションによっては、古いOSリリース向けにDockerのリポジトリが新しいBuildxパッケージの提供を止めている場合があります（Rocky Linux/RHEL 8で確認済み。Docker公式の`docker-ce-stable`リポジトリはBuildx 0.14.0が上限）。この場合は、[buildxのリリースページ](https://github.com/docker/buildx/releases)からバイナリを直接CLIプラグインとして導入してください（OSのパッケージマネージャに依存しません）:

  ```bash
  # リリースページから必要なリリース・アーキテクチャを選ぶ（例）:
  curl -fsSL -o /tmp/docker-buildx \
    https://github.com/docker/buildx/releases/download/v0.39.1/buildx-v0.39.1.linux-amd64
  chmod +x /tmp/docker-buildx
  # システム全体（root権限が必要）:
  sudo mv /tmp/docker-buildx /usr/libexec/docker/cli-plugins/docker-buildx
  # またはユーザー単位（root権限不要）:
  mkdir -p ~/.docker/cli-plugins && mv /tmp/docker-buildx ~/.docker/cli-plugins/docker-buildx
  docker buildx version
  ```

`--log-stdout` なし（デフォルト）では、生成される docker-compose.yml に `RAILS_LOG_TO_STDOUT: ""` が設定され、公式イメージのデフォルト（STDOUT 出力）を上書きしてファイルログを有効にします。Redmine のログはワークスペース配下の `log/production.log` に出力されます。`--log-stdout` を指定すると `RAILS_LOG_TO_STDOUT: "true"` に切り替わります。

**ポート自動検出と兄弟ワークスペース**: `--bind-port` を省略すると、`generate` は38080番から順に空きポートを探します。「空き」の判定は2種類あります: (1) ホスト上で現在誰もLISTENしていないこと、(2) 兄弟ワークスペースディレクトリ（このワークスペースと同じ親ディレクトリの下にある、別のディレクトリ）がそのポートを既に予約していないこと（その兄弟ワークスペースの`.rdc_state`の`redmine_bind`を参照。そのワークスペースのコンテナが現在起動していなくても対象になります）。これにより、片方がまだ起動していない（または一旦停止した）状態でも、共通の親ディレクトリを持つ2つのワークスペースが同じポートを取得してしまうことを避けられます。1階層より深くネストした配置や、無関係な場所に散らばったワークスペースは確認対象外です。`--bind-port` を明示指定すると自動検出自体が発生しないため、このチェックは行われません — 明示指定したポートが既に使用中の場合は、自動変更せずそのまま失敗します。

**テーマのアセットプリコンパイル（Redmine 6.x 以降）**: Redmine 6.x 以降ではテーマ CSS がアセットパイプライン経由で配信されるため、`assets:precompile` が必要です。`generate` が生成する Dockerfile は、テーマパスが `/usr/src/redmine/public/themes` 配下でない場合（= 6.x 系）に `docker compose build` 時に自動で `assets:precompile` を実行します。`SECRET_KEY_BASE` は `.env` の値を Docker build secret 経由で参照し、イメージレイヤーには残りません。`workspace/themes/` にテーマを配置後、`docker compose build && docker compose up -d` を実行してください。Redmine 5.x 系（テーマが `public/themes/` 配下）では `assets:precompile` は実行されません。

**バージョン・ベースイメージの検出**: `generate` は、pullしたベースイメージ内部から実際のRedmine/RedMicaバージョンを検出し、ベースイメージのdigestとともに`.rdc_state`へ記録します。これは目標イメージタグが`latest`のような可変タグの場合に重要で、[`info`](#info--ワークスペース情報表示)は指定したタグ文字列そのものではなく、実際にpullされたバージョンを報告します。ベースイメージのdigestは`generate`実行時点のスナップショットであり、その後`docker compose build`（プラグイン・gem等を組み込む）を実行しても更新されません。したがってこの値は「ワークスペースがどのベースイメージから作られたか」を識別するものであり、ビルド後の実体そのものを指すものではありません（ローカルbuildで生成されるイメージのdigestは、プラグイン構成が同一でもbuildのたびに変わり再現性がないため追跡対象にしていません）。

---

## `regenerate` — Dockerfile のみ再生成

```
redmine-docker-workspace regenerate
```

| オプション | 説明 |
|-----------|------|
| `-v`, `--verbose` | 詳細出力 |

直前の `generate` で保存された設定（`--bind-port`・`--relative-url-root`・`--extra-config-mount`・`--deployment`・`--log-stdout` 等）を変更せず、`Dockerfile` のみを再生成します。[`pre_build.d/` / `post_build.d/`](#generate--docker-設定生成) の変更を、生成済みのワークスペースへ反映したいときに使います。

この目的で `generate` を再実行すると、ホスト公開ポートの再探索、`--deployment`・`--log-stdout` の既定値へのリセット（再指定しない場合）、`migrate`/`check` ステップの未完了化、確認プロンプト（非対話環境では `--force` が無いと失敗）といった副作用があります。`regenerate` にはこれらの副作用がありません。

- 書き込むのは `Dockerfile` のみです。`docker-compose.yml`・`.env`・`config/`・`themes/`・`files/`・`plugins/` には触れず、`.rdc_state` に記録された `migrate`/`check` の状態も保たれます。
- 確認プロンプトは出ず、`--force` も不要です。非対話環境でも同じように実行できます。
- 生成した Dockerfile は `generate` と同様に構文検証されます（`docker buildx build --check`。Buildx 0.15.0 以降。それ未満では警告を表示して検証をスキップ）。検証に失敗した場合、`regenerate` は失敗終了し、既存の `Dockerfile` は元のまま残ります。
- 事前に `generate` が完了している必要があります。完了していない場合は失敗終了し、`generate` の実行を案内します。`--deployment` で生成した場合は、ワークスペースルートの `Gemfile.lock` が残っている必要があります。

`regenerate` は新しい生成時刻を `.rdc_state`（`generate_completed_at`）へ記録し、Dockerfile にも埋め込むため、ビルド済みのイメージは古いものとして扱われます。`status` は `migrate`/`check` を未完了として表示し、`docker compose build` を案内します。`regenerate` の後は `docker compose build` を実行し、通常どおり `migrate` → `docker compose up -d` → `check` と進めてください。

---

## `prepare-db` — DB 準備

```
redmine-docker-workspace prepare-db (--import-from PATH | --fresh-db | --from-external-db | --skip --reason TEXT)
```

いずれか 1 つのオプションが必須です。

| オプション | 説明 |
|-----------|------|
| `--import-from PATH` | SQL ダンプをインポート |
| `--fresh-db` | 空の DB を作成 |
| `--from-external-db` | 外部 PostgreSQL から取得してインポート |
| `--skip --reason TEXT` | スキップ（理由を記録） |

`--import-from` で指定した dump が、`db` コンテナの PostgreSQL より新しいバージョンで作られている場合、`pg_restore` がバージョン不一致で失敗します。その場合は [`upgrade-db`](#upgrade-db--postgresql-イメージのアップグレード) `--postgres-tag <TAG>` で DB イメージをより新しいメジャーバージョンへ切り替えてから、`prepare-db` を再実行してください。

---

## `upgrade-db` — PostgreSQL イメージのアップグレード

```
redmine-docker-workspace upgrade-db --postgres-tag TAG
redmine-docker-workspace upgrade-db --restore DUMP_PATH
```

どちらか一方のオプションが必須で、同時には指定できません。

| オプション | 説明 |
|-----------|------|
| `--postgres-tag TAG` | `db` サービスを `postgres:TAG` へ切り替える（リポジトリは `postgres` 固定）。TAG は先頭がメジャーバージョンの数字であること（例: `17-alpine`、`18`）。`latest` 等は拒否される |
| `--restore DUMP_PATH` | `upgrade-db` が取得した dump から DB を復元し、イメージを dump のファイル名のタグへ戻す。`DUMP_PATH` は必須で、dump の自動探索・自動採用はしない |
| `-f`, `--force` | 確認プロンプトを省略する |
| `-v`, `--verbose` | 詳細ログを出力 |

PostgreSQL はメジャーバージョンが変わるとデータの格納形式に互換性がなく、ベースOS（`alpine` と Debian 系など）が異なる場合も照合順序の違いでインデックスが不整合になり得ます。このため、イメージのタグを変えて既存の DB データをそのまま使うことはできません。`upgrade-db` は、論理バックアップ（`pg_dump`）を経由して移行します。稼働中の DB から dump を保存し、DB ボリュームを置き換え、新しい空の DB へ dump をリストアします。タグは文字列として比較するため、`14` から `14-alpine` への変更も移行の対象です。ダウングレードを事前に禁止することはせず、旧バージョンへ dump をリストアできない場合に失敗します。

動作は `prepare-db` の実施状況（`import_status`）で異なります。

- **`prepare-db` 未実施**（引き継ぐ DB データがない）: `docker-compose.yml` の `db` のイメージ行とデータボリュームのマウント先、`.rdc_state` の `postgres_image_tag` だけを更新します。dump の取得・コンテナ操作・確認プロンプトはなく、`migrate`・`check` の状態も変更しません。
- **`prepare-db` 実施済み**: 確認プロンプトの後（`--force` で省略。非対話環境では `--force` なしだと失敗）、次を実行します。
  1. 旧 DB を起動し、`dbdump/upgrade_db_from_<旧タグ>_<YYYYMMDD-HHMMSS>.dump` へ保存する
  2. DB コンテナを停止し、旧 DB ボリュームを削除する（**後戻りできない点**）
  3. `docker-compose.yml` と `postgres_image_tag` を更新し、`migrate`・`check` を `pending` に戻す
  4. 新しい空の DB を起動し、dump をリストアする

  完了後は `docker compose build`、`migrate`、`docker compose up -d`、`check` を再実行してください。dump は自動では削除されないため、不要になれば手動で削除してください。

指定したタグが記録済みの `postgres_image_tag` と同一の場合は、何も変更せず正常終了します。`postgres_image_tag` が記録される前に generate 済みのワークスペースは、`postgres:14-alpine` とみなします。

`docker-compose.yml` のデータボリュームのマウント先はメジャーバージョンで決まります。17以下は `/var/lib/postgresql/data`、18以上は `/var/lib/postgresql` です（公式イメージは18以降、データをメジャーバージョン別のディレクトリへ保存します）。`upgrade-db` はイメージ行と同時にこれを書き換え、`docker-compose.yml` のそれ以外の行は変更しません。

**旧 DB ボリュームの削除後に失敗した場合**、復元するまで DB は使用できません。エラーメッセージに保存済みの dump と復旧コマンドが表示されます。

```
redmine-docker-workspace upgrade-db --restore <dump のパス>
```

`--restore` は、現在の DB ボリュームを削除し、イメージ行とマウント先を dump のファイル名のタグへ書き換え、dump をリストアして、`migrate`・`check` を `pending` にします。`prepare-db` の実施は問わず、同じ dump で繰り返し実行できます。

実行の前提（どちらのオプションも共通）: `generate` が完了していること、Redmine コンテナが停止していること（`docker compose down`）、`auto` が同じワークスペースに実行中でないこと、Docker デーモンに疎通できること。満たされない場合は何も変更しません。

---

## `migrate` — マイグレーション実行

```
redmine-docker-workspace migrate
```

`db:migrate` と `redmine:plugins:migrate` をコンテナ内で実行します。

---

## `check` — 動作確認

```
redmine-docker-workspace check
```

起動中の Redmine への HTTP アクセスを確認します。

---

## `dbdump` — DB ダンプ

```
redmine-docker-workspace dbdump [--dump-filename FILENAME]
```

ワークスペースの `db` コンテナから `pg_dump` を実行し `./dbdump/` に保存します。パイプラインの必須ステップではなく、任意のタイミングで使用できます。

---

## `status` — 状態確認

```
redmine-docker-workspace status [--json]
```

| オプション | 説明 |
|-----------|------|
| `--json` | 同じステップ・進捗情報をJSON形式で標準出力へ出力 — [機械可読リファレンス](REFERENCE-JSON-ja.md)参照 |

現在のパイプライン進捗、インストール済みプラグイン一覧、次のアクションを表示します。

**表示例:**

```
[init]       done
[generate]   done [deployment build]
[prepare-db] done
[migrate]    done
[check]      done

Plugins:
  redmine_agile              https://github.com/example/redmine_agile.git (ref: v1.6.0) [version: v1.6.0]
  my_custom_plugin           https://github.com/example/my_custom_plugin.git
  legacy_plugin              [manual]

Themes:
  farend_fancy               (manual)

Next action: All steps complete. Redmine is running at http://127.0.0.1:38080/.
```

`generate --deployment` で構築した場合、generate 行に `[deployment build]` が付きます。プラグインを追加・削除した後にイメージの再ビルドが必要な場合、または Redmine 6.x 系でテーマを追加・更新した後にイメージの再ビルドが必要な場合は、`docker compose build` の実行を案内します。

全ステップが`done`（`check`含む）であっても、それだけでは現在Redmineが起動中であることを意味しません — `check`は過去のある時点で検証に成功したという記録であり、その後`docker compose down`しても`check`の完了状態はリセットされません。`status`はこれを踏まえ、全ステップ完了済みでもRedmineコンテナが現在起動していなければ、完了とは案内せず`docker compose up -d`を案内します。

使用中の Docker が rootful（`docker` グループ所属等による、実質 root 権限での実行）で動作している場合、`status` はセキュリティ上のリスクがある旨の警告を表示します（[rootless Docker](https://docs.docker.com/engine/security/rootless/) への切り替えを検討してください）。

---

## `info` — ワークスペース情報表示

```
redmine-docker-workspace info [--json]
```

| オプション | 説明 |
|-----------|------|
| `--json` | 同じ内容をJSON形式で標準出力へ出力 — [機械可読リファレンス](REFERENCE-JSON-ja.md)参照 |

外部ツール（複数ワークスペースを管理するレジストリ等）向けの読み取り専用スナップショットです。人間へパイプライン進捗を案内する`status`とは異なり、対象製品種別・`base_image_tag`（実際に使用しているベースイメージの完全な参照。例: `futuremine/redmine:7.0.0`。ワークスペースをどの入力モードで作成したかに関わらず同じ意味を持つ）・実際に検出されたRedmine/RedMicaバージョン（`redmine_version`。[バージョン・ベースイメージの検出](#generate--docker-設定生成)参照）・使用イメージ名・bindアドレス・`relative_url_root`・ワークスペースパス・各ステップ完了状況・検証要約（`check`が生成したmanifestより。`base_image_digest`を含む）・コンテナ稼働状態を出力します。他の大半のサブコマンドと異なり、`info`はDockerデーモンを前提としません。稼働状態の取得のみベストエフォートで試み、疎通できない場合は「不明」として扱ったうえで、他の情報は通常通り出力し正常終了します。

さらに以下の5項目も出力します（いずれも取得不能時は他の出力項目を妨げず、不明として明示します）。

- **Rubyバージョン**（`ruby`行）: `generate`時にベースイメージのENV `RUBY_VERSION`から検出した値。取得できない場合は`unknown`
- **プラグイン一覧**（`Plugins:`セクション）: `plugins/`配下の導入済みプラグイン名と、`.rdc_plugins`に追跡情報（取得元URL・ref）がある場合はそれも表示（`status`の表示と同一書式）。プラグイン追加時に版情報が記録されていれば`[version: ...]`として併記。`--json`では`plugins`の各要素が`name`・`source`・`ref`・`version`（未記録は`null`）を持つ。追跡情報が無い手動配置のプラグインは`[manual]`と表示
- **PostgreSQLイメージタグ**（`postgres`行）: `.rdc_state`に記録された`postgres_image_tag`（例: `postgres:17-alpine`）。記録がない（記録される前にgenerate済み、またはgenerate未実施）場合は`unknown`。[`upgrade-db`](#upgrade-db--postgresql-イメージのアップグレード)で変更される
- **DBコンテナ稼働状態**（`Runtime:`セクションの`db_state`/`db_started_at`）: redmineコンテナとは独立に、DBサービスコンテナの稼働状態をベストエフォートで取得
- **DB接続情報**（`Database:`セクション）: ホスト（`db`）・内部ポート（`5432`）のみ。データベース名・ユーザー名・パスワード等は、ポートを公開した場合に総当たり攻撃の手がかりを与えるため意図的に出力しない。`postgres_publish_port`が設定されている場合は外部公開ポートも表示。`generate`未完了の場合はセクション自体を省略

ワークスペースが未初期化（またはクリーン済み）の場合は失敗します。`--json`指定時は、エラーもプレーンテキストではなく標準出力へのJSONとして返すため、成功時・失敗時とも同じ方法でパースできます。

---

## `add-plugin` — プラグイン追加

```
redmine-docker-workspace add-plugin URL [--ref REF] [--name NAME] [--force]
```

| オプション | 説明 |
|-----------|------|
| `URL` | プラグインの git リポジトリ URL（必須） |
| `--ref REF` | タグまたはブランチ（省略時: デフォルトブランチ） |
| `--name NAME` | インストール先ディレクトリ名（省略時: URL のベース名） |
| `--force` | 既存ディレクトリを強制再クローン（記録済みのURL・refと一致する場合も再クローン） |

クローン時に、取得元URL・refに加えて実際にクローンした版を記録します。クローンしたコミットにちょうど一致するタグがあればタグ名、無ければ短縮コミットハッシュです。`status`・`info`では`[version: ...]`として表示します。判定はローカルのみで行い、追加のネットワークアクセスはしません。この機能の導入前に追加したプラグイン、`--force`なしで既存ディレクトリを管理下に採用したプラグイン、`[manual]`のプラグインには版が記録されません。記録するには、`add-plugin --force`を再実行してください（URL・refが記録済みの内容と同じでも再クローンし、版を記録します）。この再実行は、`--ref`を省略して追加したプラグインを、既定ブランチの最新の内容へ取り直す用途にも使えます。
---

## `remove-plugin` — プラグイン削除

```
redmine-docker-workspace remove-plugin <plugin_name> --force
```

逆マイグレーション（`redmine:plugins:migrate VERSION=0`）を実行してから、プラグインディレクトリを削除します。`--force` は必須です。

Dockerデーモンに疎通できない場合、`remove-plugin` はRedmineが起動中かどうかを確認できません。その旨を警告したうえで続行の確認を求めます（`--force` でプロンプトを省略）。

---

## `export-gemfile-lock` — Gemfile.lock の取り出し

```
redmine-docker-workspace export-gemfile-lock [--force]
```

`docker compose build` 済みのイメージからコンテナ内の `/usr/src/redmine/Gemfile.lock` をワークスペースルートにコピーします。パイプラインの必須ステップではなく、任意のタイミングで実行できます。

| オプション | 説明 |
|-----------|------|
| `--force` | 既存の `Gemfile.lock` を確認なく上書き |

**利用フロー:**

```
# 1. 通常ビルドで Gemfile.lock を確定させる
docker compose build

# 2. イメージから取り出す
redmine-docker-workspace export-gemfile-lock

# 3. 以降は再現性のあるビルドを使う
redmine-docker-workspace generate --deployment
docker compose build
```

イメージが存在しない場合（`docker compose build` 未実施）はエラーになります。

---

## `clean` — リセット

```
redmine-docker-workspace clean
```

生成ファイルを削除し、ワークスペースの状態をリセットします。再構築は `generate` から始めてください。

Dockerデーモンに疎通できない場合、`clean` はComposeが起動中かどうかを確認できません。その旨を警告したうえで続行の確認を求めます（`--force` でプロンプトを省略）。

---

## トラブルシューティング

### 一時ファイルの権限エラー

ホスト側で `/tmp` に書き込めない場合は、書き込み可能なディレクトリを作成し、実行するシェルで `TMPDIR` をエクスポートしてください。`redmine-docker-workspace` の `generate`、`migrate`、`check` などや、`docker compose build` を直接実行する前に設定します。ビルドのメタデータを含むホスト側の一時ファイルの保存先を指定できます。

```bash
mkdir -p "$HOME/tmp"
export TMPDIR="$HOME/tmp"
```
