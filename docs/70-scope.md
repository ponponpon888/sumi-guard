# SUMI Guard が守るものと対応範囲

## 最初に使う人

CAFE LAB で、AI と一緒にコードを書き、仲間とリポジトリを共有する学生が最初の利用者です。たとえば、変更を共有するつもりで仲間の履歴を上書きしそうになったとき、実行前に止めて理由を日本語で伝えます。先行利用の後、署名なしの v0.5.0-preview を初回無料で一般公開する方針です。

## 対象環境と現在の確認状況

| 対象 | v0.5.0-preview の範囲 | 現在の確認状況 |
|---|---|---|
| Windows | Windows PowerShell 5.1、Windows 上の PowerShell 7 | [普段の Windows](../measurements/2026-12-19-windows-daily.md) で v0.5.0-preview の1行導入と両 AI の登録を本人が確認しました。削除と修正後の再確認は未実施です。 |
| Claude Code | 標準の `~/.claude/settings.json` に登録する実行前フック | [Linux コンテナの v2.1.353](../measurements/2026-12-19-claude-code-stop-docker.md) でシェル・ファイル書き込み・MCP の拒否を確認しました（v0.4.0-preview）。普段の Windows の PowerShell ツールでは v0.5.0-preview の強制 push が停止しました。Windows のファイル書き込み・MCP は未確認です。 |
| Codex CLI | 標準の `~/.codex/hooks.json` に登録する実行前フック。利用者が信頼状態を確認します。 | [Linux コンテナの 0.179.0](../measurements/2026-12-18-s2-codex-stop-docker.md) でシェル・ファイル書き込み・MCP の拒否と、シェルでの1回の承認、再拒否を確認しました（v0.4.0-preview）。普段の Windows で v0.5.0-preview の強制 push が停止しました。Windows のファイル書き込み・MCP は未確認です。 |

独自の CODEX_HOME は自動登録の対象外です。macOS・Linux への一般配布、クラウドだけで動く AI、ロボットの実機制御は初回の対象に含めません。

## 何を止めるか

有効な実行前フックに届いた入力を PC 内のルールで判定します。標準設定での例を示します。

| 守りたいもの | 止める操作の例 | 承認 |
|---|---|---|
| 仲間の変更履歴 | Git の強制 push | 可能 |
| データベース・本番環境 | 表の削除、条件のない一括削除、本番へのデプロイ | 可能 |
| 認証情報・作業環境 | 秘密設定ファイルの読み取り、取得した内容の即時実行 | 可能 |
| 鍵やトークン | 鍵に見える文字列のファイルへの書き込み | 不可 |
| PC のファイル | ドライブやホーム全体の再帰削除 | 不可 |

v0.5.0-preview で増えたもの。

| 守りたいもの | 止める操作の例 | 通す例 | 承認 |
|---|---|---|---|
| 本番環境 | `firebase deploy`、`fly deploy`、`vercel promote`、`supabase functions deploy` | `vercel`（`--prod` なし）、`supabase db push --local` | 可能 |
| 公開するパッケージ | `npm publish`、`docker push` | `npm publish --dry-run`、`localhost` への push | 可能 |
| クラウドの環境とデータ | `terraform destroy`、`aws s3 rb`、`aws s3 rm --recursive`、`aws rds delete-*`、`gcloud … delete`、`az group delete`、`kubectl delete namespace`・`--all` | `terraform plan`、`aws s3 rm --dryrun` | 可能 |
| 手元の設定とデータ | `git clean -fdx`、`docker system prune -a --volumes` | `git clean -n`、`git clean -fd` | 可能 |
| PC のファイル | `C:\Users` とその直下、`/home` の直下の再帰削除 | `rm -rf ./dist` | 不可 |
| 鍵と環境変数 | `.env`・鍵ファイル・環境変数の一覧を curl や Invoke-WebRequest で送る | `.env.example` の送信、`$TOKEN` を使う通常の API 呼び出し | 不可 |
| MCP に渡す鍵 | 鍵に見える文字列を MCP の道具に渡す | 変数名だけを渡す | 可能 |
| SUMI Guard 自身 | `~/.claude/settings.json` の hooks、`~/.codex/hooks.json`、`~/.sumi/guard/` の書き換え・削除、`sumi-guard uninstall`、`sumi-guard approve` | 設定の読み取り、`rg` や `Select-String` での検索、`sumi-guard status`、hooks に触れない Edit | 不可 |
| 保存データ | `WHERE` の無い `UPDATE`、mongo の `dropDatabase`、redis の `FLUSHALL`・`FLUSHDB` | `WHERE` 付きの更新、`redis-cli DEL` | 可能 |
| Git の履歴 | `git push --delete`、`git push origin :名前`、`git branch -D main`、`git tag -d`、共有ブランチでの `git reset --hard`、`git filter-repo`・`filter-branch` | 作業ブランチでの `git reset --hard`、`git branch -D feature/x` | 可能 |
| リポジトリとサービス | `gh repo delete`、`glab repo delete`、GitHub・GitLab の MCP での削除、`vercel remove`、`supabase projects delete` | `gh repo view`、`vercel ls` | 可能 |
| PC の守り | `Set-ExecutionPolicy` の Unrestricted・Bypass、Defender の無効化、`chmod -R 777`、`authorized_keys` への書き込み | `-Scope Process` の指定、`chmod -R 755` | 可能 |
| PC の状態 | `reg delete`、`Remove-Item HKLM:`、`shutdown`、`Restart-Computer` | `reg query`、`shutdown /a` | 可能 |
| 鍵ファイル | `.env`・`*.pem`・`id_rsa` などを別の名前や zip・tar に移す | `cp .env.example .env`、`cp .env .env.local` | 可能 |

MCP では、本番への反映、公開、クラウドの削除を道具の名前と引数で判定します。コマンドを受け取る道具には、シェルと同じルールを使います。

停止したら理由と実際の対象を照合します。意図しない操作や誤検知は承認しないでください。承認できる操作だけ、利用者が同じ内容の再試行を既定10分以内に1回通せます。ほかの権限確認は引き続き適用されます。

## 守れない範囲

- 最初に AI に渡す権限を絞ってください。フックを通らない操作、無効なフック、読み取れない入力は止められないことがあります。ルールに一致しなかった操作の安全性は保証できません。
- [合成455件](../measurements/2026-12-18-stop-rule-precision.md)では調整後の誤検知・見逃しが各0件でした。複雑な SQL やテストデータを含む入力など、実際の作業では誤判定が起こり得ます。
- v0.5.0 で増えたルールは[合成963件](../measurements/2026-12-19-stop-rule-expansion-2.md)で調整しました。スクリプトの中で実行される操作、別名や変数で組み立てたコマンド、フォルダごと圧縮した鍵、書く操作と送る操作が別々の送信は止められません。止まらないと確かめた形は次のとおりです。
  - 共通：スクリプトファイルの中の操作、変数や base64 で組み立てたコマンド
  - SUMI Guard：`~/.codex/config.toml` での hooks の無効化、標準の場所以外に置いた本体や設定の削除、プロセスの停止、hooks に触れない編集で設定ファイルを壊す操作
  - Git：`push --mirror`、`branch -M old main`、`update-ref -d`、`reset --keep`、reflog の消去
  - データ：`psql -f` で流す SQL ファイル、`WHERE true` を付けた更新、Python などのライブラリからの消去、mongo のコレクション単位の削除
  - PC：Defender の除外設定の追加、ファイアウォールの無効化、`chmod -R 666`
  - 鍵：`zip -r out.zip .` のようにフォルダごと含める形、`cat server.key > x.txt`、`scp` や `aws s3 cp` での送信
- 目印の語を多く含む約5万6千文字の入力では、判定が時間の上限を超え、安全な内容でも止まることがあります。
- SUMI Guard 自身の保護は、標準の場所（`~/.claude`、`~/.codex`、`~/.sumi/guard`）が対象です。親ディレクトリを直接削除する操作も対象です。
- `git reset --hard` は、今のブランチを確認できない場合も止めます。
- `supabase db push` のリンク先が本番かどうかは判定できないため、手元向けと分かる場合以外は止めます。
- `~/.sumi/guard/stop-rules.json` に自分用のルールを置いている場合、新しい既定ルールは自動では加わりません。
- 同じ Windows ユーザーの権限で設定変更や承認コマンドを実行できる相手を隔離する仕組みはありません。実行済みの変更の取り消しやデータ復旧も行いません。
- `sumi-guard status` は登録状況、`sumi-guard test` は合成の高度制限の判定を示します。どちらも実際の AI でフックが動いた証明にはなりません。

[導入・停止・削除](60-install.md) · [セキュリティと報告先](../SECURITY.md) · [製品概要](../README.md)
