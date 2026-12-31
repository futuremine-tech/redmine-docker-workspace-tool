# 変更履歴

本プロジェクトの主な変更はすべて本ファイルに記録します。

形式は[Keep a Changelog](https://keepachangelog.com/en/1.1.0/)に準拠しています。

## [0.9.9] - 2027-01-01

### 追加

- `upgrade-db`サブコマンドを新設しました。ワークスペースのPostgreSQLイメージを、dumpを経由して安全に切り替えます。`--restore`で、取得したdumpから元のデータベースへ戻せます。詳細は[サブコマンドリファレンス](../docs/REFERENCE-ja.md#upgrade-db--postgresql-イメージのアップグレード)を参照してください。
- `generate --postgres-tag TAG`で、`db`サービスのPostgreSQLイメージタグを指定できるようにしました（既定: `17-alpine`）。詳細は[サブコマンドリファレンス](../docs/REFERENCE-ja.md#generate--docker-設定生成)を参照してください。

### 変更

- **非互換の変更**: `generate`はPostgreSQLのイメージタグを記録し、記録済みのタグと異なる場合は失敗します。記録のないワークスペースは`postgres:14-alpine`とみなします。現在のデータベースを維持するには、`--postgres-tag 14-alpine`を指定してください。DBイメージを変更するには`upgrade-db`を使います。

## [0.9.8g] - 2026-12-20

### 追加

- `regenerate`サブコマンドを新設しました。直前の`generate`で保存された設定（`--bind-port`・`--relative-url-root`・`--extra-config-mount`・`--deployment`・`--log-stdout`等）を変更せず、`Dockerfile`のみを再生成します。`pre_build.d/`・`post_build.d/`の変更を、`generate`を再実行せずに反映できます。`generate`の再実行と異なり、ポートの再探索、`--deployment`・`--log-stdout`のリセット、`migrate`/`check`ステップの未完了化、確認プロンプトがなく、`Dockerfile`以外の生成物には触れません。詳細は[サブコマンドリファレンス](../docs/REFERENCE-ja.md#regenerate--dockerfile-のみ再生成)を参照してください。
- `status --json`に、`plugins/`配下のプラグイン一覧を示す`plugins`フィールドを追加しました。形式は`info --json`の`plugins`と同じです（`name`・`source`・`ref`・`version`。追跡情報のないプラグインは`null`）。詳細は[機械可読リファレンス](../docs/REFERENCE-JSON-ja.md)を参照してください。

## [0.9.8f] - 2026-12-19

### 追加

- `generate`が、ワークスペース直下の任意の`post_build.d/`ディレクトリの内容も、生成するDockerfileの`bundle install`の直後・アセットのプリコンパイルの前に挿入するようになりました。インストール済みのgemを必要とする手順（例: プラグインが要求するRailsジェネレータのタスク）に使えます。詳細は[サブコマンドリファレンス](../docs/REFERENCE-ja.md#generate--docker-設定生成)を参照してください。

### 変更

- **非互換の変更**: カスタムビルド手順のファイル`pre_build.dockerfile`・`pre_build.deployment.dockerfile`を、ドロップイン方式のディレクトリ`pre_build.d/`へ置き換えました。直下の通常ファイルをすべて、ファイル名の昇順で連結して`FROM`行の直後に挿入するため、プラグインや用途ごとにファイルを分けて管理できます。名前が`.`で始まる、または`.bak`で終わるファイルとサブディレクトリは対象外です。旧ファイルは読み込まれなくなり、自動の移行もありません。使っている場合は、内容を`pre_build.d/`配下のファイル（例: `pre_build.d/10-internal-ca`）へ移してください。`pre_build.d/`・`post_build.d/`は通常のビルドと`--deployment`のビルドの両方に適用されるため、これまで`pre_build.dockerfile`にだけ書いていた内容も、deploymentイメージに含まれるようになります。意図しない場合は、deploymentビルドの前に該当ファイルをディレクトリから外してください。

### 修正

- `add-plugin --force`が、指定したURL・refが記録済みの内容と一致する場合も再クローンするようになりました。これまではこの場合「Nothing to do」で終了していたため、`--ref`を省略して追加したプラグインを最新の内容へ取り直せず、版情報の記録導入前に追加したプラグインは、削除して追加し直さないと版を記録できませんでした。`--force`なしの動作は変わりません。

## [0.9.8e] - 2026-12-17

### 追加

- `add-plugin`が、クローンしたプラグインの版（コミットに一致するタグ名、無ければ短縮コミットハッシュ）を記録し、`status`・`info`が`[version: ...]`として表示するようになりました。`info --json`の`plugins`の各要素にも`version`（未記録は`null`）が加わります。既に追加済みのプラグインに版を記録するには、`add-plugin --force`を再実行してください。

### 修正

- `info --json`が、文字列値をJSONエスケープして出力するようになりました。従来は、値に`"`や`\`などが含まれると、不正なJSONになることがありました。

## [0.9.8d] - 2026-12-15

### 修正

- `info`のDBコンテナ稼働状態（`db_state`/`db_started_at`）が、redmineコンテナ自身の稼働状態に依存しなくなりました。従来は、redmineコンテナが停止中だと、DBコンテナが実際には稼働中でも`stopped`と表示され、逆にredmineコンテナが稼働中でもDB固有のコンテナが見つからない場合は誤って`running`と表示されていました。いずれも、DBサービス自身のコンテナのみから判定するようになりました。
- `check`が、応答を検証する前にHTTPリダイレクト（例: `login_required`が有効なRedmineインスタンスが`/login`へ返す302）を追跡するようになりました。これにより、実際には起動しているのに`check`が失敗する問題が解消されます。
- `prepare-db --import-from`の`psql`フォールバック（指定したdumpで`pg_restore`が失敗した場合に使われます）が、文単位のエラーを無言で握りつぶさなくなりました。一部の文が失敗しつつ全体としては取り込みが完了した場合、エラー件数と内容をWARNINGとして表示するようになり、部分的な取り込みを正常完了と誤認しなくなりました。

## [0.9.8c] - 2026-12-13

### 修正

- `remove-plugin`の逆マイグレーションが、正しいrakeタスク（`redmine:plugins:migrate`。従来は誤って単数形`redmine:plugin:migrate`を呼んでいました）を呼び出すようになり、`VERSION=0`・`NAME=...`・`RAILS_ENV=production`を1つの文字列に結合せず別々の引数として渡すようになりました。これにより、プラグインのマイグレーションが実際に逆実行されます（従来はタスク呼び出し自体が失敗し、無言で何もしていませんでした）。
- `add-plugin --force`が、サイドカーファイル無しでRDCが採用したプラグインディレクトリ（RDCがcloneしたのではなく手動で配置し、メタデータのみ記録していたもの）に対しても実際に削除・再clone（指定したURL/refから）するようになりました。他のプラグイン状態での`--force`の既存動作と同様です。従来はこのケースで`--force`が何も効果を持ちませんでした。`--force`を指定しない場合も、このプラグインを採用する際に、代わりに`--force`で内容を置き換えられる旨の案内を表示するようになりました。

## [0.9.8b] - 2026-12-11

### 追加

- `generate`が、ホストのプロキシ環境変数（`HTTP_PROXY`・`HTTPS_PROXY`・`http_proxy`・`https_proxy`）を、生成する`docker-compose.yml`の`build.args`へ`${VAR}`参照として渡すようになりました。`docker compose build`実行時にそのコマンド自身の環境から値を解決できます。詳細は[サブコマンドリファレンス](../docs/REFERENCE-ja.md#generate--docker-設定生成)を参照してください。

### 修正

- `.env`・`.rdc_state`を一時ファイル経由で更新するコマンドが、既存ファイルから削除する対象が無い場合に`set -e`下で失敗しなくなりました。あわせて、エクスポートした`TMPDIR`がこれらの一時ファイルに対して尊重されることを確認しました（既定の`/tmp`に書き込めないホスト向け）。詳細は[トラブルシューティング](../docs/REFERENCE-ja.md#一時ファイルの権限エラー)を参照してください。

## [0.9.8a] - 2026-12-09

### 追加

- `generate`が、ワークスペースルートの`pre_build.dockerfile`（`--deployment`build時は`pre_build.deployment.dockerfile`）の内容を、生成するDockerfileの`FROM`直後に挿入するようになりました。`apt-get`・`bundle install`実行前に必要なビルドステップ向けです（例: TLSインスペクションを行うプロキシ環境でのCA証明書の追加信頼）。どちらのファイルも必須ではなく、存在しない場合は`generate`の出力は変わりません。挿入後、`generate`は`docker buildx build --check`で生成したDockerfileを検証します（Buildx 0.15.0以降が必要。それより古いBuildxでは警告を表示して検証をスキップするだけで、`generate`自体は失敗しません）。詳細は[サブコマンドリファレンス](../docs/REFERENCE-ja.md#generate--docker-設定生成)を参照してください。

## [0.9.8] - 2026-12-05

### 追加

- `info`（人間可読形式・`--json`の両方）が以下も出力するようになりました: ベースイメージから検出したRubyバージョン（`ruby_version`）、導入済みプラグイン一覧（追跡情報がある場合は取得元URL・refも含む、`plugins`）、redmineコンテナとは独立したDBサービスコンテナの稼働状態（`runtime.db`）、DB接続情報（`db_connection`。ホスト・ポートのみで、データベース名・ユーザー名・パスワードは、ポート公開時に認証試行の手がかりを与えないよう意図的に出力しない）。
- `generate`に新オプション`--db-bind-host HOST`を追加しました。PostgreSQL公開ポートのバインドホストを指定します（`--db-publish-port`指定時のみ意味を持つ）。既定値は`127.0.0.1`（ループバック限定）です。

### 変更

- **破壊的変更**: `generate`の`--db-publish-port`は、既定で全ネットワークインターフェース（`0.0.0.0`）ではなく`127.0.0.1`へバインドするようになりました。Redmine側の`--bind-host`の既定（ループバック限定）に揃えています。従来の全インターフェース公開（LAN からのPostgreSQLアクセス等）に依存していた場合は、`--db-bind-host 0.0.0.0`を明示的に指定して従来の挙動に戻してください。

## [0.9.7] - 2026-09-02

### 追加

- 新サブコマンド`auto`: `init`・`generate`・`prepare-db`・`docker compose build`・`migrate`・`docker compose up -d`・`check`を1つのコマンドで順に実行します（newモードのワークスペース向け）。`--add-plugin URL[#ref]`（複数回指定可）でbuildステップ前にプラグインを導入できます。`DB_PASSWORD`はプロンプトせず自動生成します。同一ワークスペースへの二重実行は拒否され（`.rdc_auto.lock`）、実行中は`init`/`generate`/`prepare-db`/`migrate`/`check`をそのワークスペースへ直接実行することも拒否されます。詳細は[サブコマンドリファレンス](../docs/REFERENCE-ja.md#auto--ワークスペースを1コマンドで構築)を参照してください。
- `status --json`: 人間可読の`status`出力と同じステップ・進捗情報をJSONで出力します。`url`フィールド（`generate`完了後のRedmineアクセスURL。Redmineが現在稼働中かどうかに関わらず含まれる）を含みます。
- `init --list --json` / `init --list-all --json`: 同じタグ一覧をJSONで出力します（`auto`/`init`実行前のバージョン選択UIなどに利用）。
- 新規[機械可読リファレンス](../docs/REFERENCE-JSON-ja.md)を追加し、`info`・`status`・`init --list`/`--list-all`の`--json`出力を文書化しました。
- `generate`の自動ポート選択（`--bind-port`省略時）は、兄弟ワークスペースディレクトリが（コンテナが現在稼働していない場合も含め）`.rdc_state`に記録済みで予約済みのポートも避けるようになりました（ホスト上で現在使用中のポートだけでなく）。
- `info`・`status`・`check`の検証manifestに`base_image_tag`（実際に使用しているベースイメージの完全な参照。例: `futuremine/redmine:7.0.0`）が含まれるようになりました。どの入力モード（`--redmine`/`--redmica`/`--base-image`）でワークスペースを作成したかに関わらず同じ方法で解決されます。

### 変更

- `auto`の`--add-plugin`は、`generate`の前ではなく後に実行されるようになりました（従来の順序に技術的な必要性はなく、内部的な実行順序に依存していた場合のみ影響します）。
- `info`の`--json`・人間可読出力は`target_image_tag`を含まなくなりました。代わりに新しい`base_image_tag`フィールドを使用してください。`status`の人間可読出力は、入力モードに関わらず同じ`base_image_tag`ベースの`image:`行を表示するようになりました（従来は`--base-image`ワークスペースのみ別形式の`image: ... (explicit)`を表示していました）。検証manifestの`target`フィールドは、`<product>:<target_image_tag>`ではなく`base_image_tag`になりました。

### 修正

- `status`（および`status --json`）は、全パイプラインステップが`done`であってもRedmineコンテナが現在稼働していない場合（`docker compose down`後等）に「全ステップ完了」・Redmine稼働中と誤って報告しないようになりました。この場合は`docker compose up -d`を案内します（`external.compose_runtime`がすでに表示していた内容と一致）。
- `--base-image`ワークスペースが、`redmine_version`に実際のRedMicaバージョンの代わりに裏側のRedmineバージョン（またはその逆）を報告しなくなりました。`info`の`product`フィールドも、空欄のままだった`--base-image`ワークスペースで正しく埋まるようになりました。

## [0.9.5] - 2026-08-27

### 修正

- Redmine 6.x系の`assets:precompile`ビルドステップが`plugins`をbind mountしておらず、プラグインのアセット（CSS・画像等）がコンパイル結果から黙って除外される問題を修正しました。View Customize等のプラグインは実行時に`ActionController::RoutingError (No route matches [GET] "/assets/plugin_assets/<plugin>/...")`で失敗していました。生成されるDockerfileは、このステップにも`bundle install`ステップと同様に`plugins`をbind mountするようになりました。

## [0.9.4] - 2026-08-22

### 追加

- 新サブコマンド`info`: ワークスペース状態の読み取り専用・機械可読スナップショット（対象製品種別・イメージ・bindアドレス・各ステップ完了状況・検証要約・コンテナ稼働状態）をテキストまたはJSON（`--json`）で出力します（外部ツール向け）。
- `generate`が、pullしたベースイメージ内部から実際のRedmine/RedMicaバージョンを検出し、`info`経由で報告するようになりました。`latest`のような可変タグでも実バージョンが分かります。
- Rootless Docker対応: rootless Dockerデーモンを検出した場合、ワークスペースファイルはグループID 0を使用します。
- Docker疎通不可時の扱いがサブコマンド間で一貫するようになりました: `info`等Dockerに依存しないコマンドは、Docker疎通不可時でも動作します。

### 修正

- 検証manifestのdigestフィールドが、実際にはDockerイメージの実digestではなく対象イメージタグのコピーになっていた問題を修正しました。現在は実際のベースイメージdigestが入り、フィールド名も`base_image_digest`に変更されました。

## [0.9.3] - 2026-08-12

### 追加

- `--redmine TAG`が、タグのバージョンに応じて自動的にイメージリポジトリを選択するようになりました: `7.0.0`以降（および`latest`等の非セマンティックバージョンタグ）は`futuremine/redmine:TAG`（OSパッケージのセキュリティパッチ適用済み、Redmine 7.0+の添付ファイルプレビュー機能に必要なPandocを同梱）を使用します。`7.0.0`未満のタグは引き続き公式の`redmine:TAG`を使用します。バージョンに関わらず公式イメージを強制する場合は、代わりに`--base-image redmine:TAG`を使用してください。解決された`futuremine/redmine:TAG`が利用できない場合、`generate`は`--base-image`での再実行を案内して失敗します（自動フォールバックはありません）。
- `init --list`が、公式`redmine`タグ（`< 7.0.0`）に加えて`futuremine/redmine`タグ（`>= 7.0.0`）も表示するようになりました（新しい選択挙動と一致）。`init --list-all`は、このバージョンによる絞り込みを行わず両リポジトリの全タグを表示します。

## [0.9.2] - 2026-08-12

### 修正

- Redmine 6.x系の`assets:precompile`ビルドステップ（0.9.1で導入）が、`secret_key_base`ビルドシークレットの読み取り時に`Permission denied`で失敗する問題を修正しました。生成されるDockerfileは、non-rootの`redmine`ユーザーが読み取れるよう`mode=0444`でシークレットをマウントするようになりました。
- 同じ`assets:precompile`ステップが`Please configure your config/database.yml first`で中断する問題を修正しました。生成されるDockerfileは、このステップにも`bundle install`ステップと同様に`config/database.yml`をbind mountするようになりました。

## [0.9.1] - 2026-08-12

### 追加

- `generate`向け`--extra-config-mount FILENAME`オプション: `config/FILENAME`をコンテナ内の`/usr/src/redmine/config/FILENAME`へbind mountします（複数回指定可）。Redmine本体がサンプルを同梱していないプラグイン固有の設定ファイル（例: `redmine_solid_queue`プラグイン向けの`config/queue.yml`）向けです。
- `generate`が、オプション不要で`config/additional_environment.rb`を常に`configuration.yml`・`database.yml`と並んでコンテナ内へbind mountするようになりました。ワークスペースにファイルがまだ無い場合は、イメージの`additional_environment.rb.example`（全コメント・安全な無害設定）からscaffoldされます（既存ファイルは上書きされません）。
- Redmine 6.x向けテーマアセットの自動precompile: テーマコンテナパスが`public/themes/`配下でない場合、生成されるDockerfileは`docker compose build`時に`assets:precompile`を実行するようになりました。`SECRET_KEY_BASE`はDockerビルドシークレット経由で`.env`から読み取られ、イメージレイヤーには一切保存されません。`status`は導入済みテーマの一覧表示と、6.x系でのテーマ変更後のリビルド案内を行うようになりました。

### 修正

- Bundler 4.x（コマンドラインフラグ`--without`を廃止）での`bundle install`失敗（終了コード15）を修正しました。生成されるDockerfileは、`bundle install`の前に`bundle config set --local without '...'`を使用するようになりました。
