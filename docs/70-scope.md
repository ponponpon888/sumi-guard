# SUMI Guard が守るものと対応範囲

## 最初に使う人

CAFE LAB で、AI と一緒にコードを書き、仲間とリポジトリを共有する学生が最初の利用者です。たとえば、変更を共有するつもりで仲間の履歴を上書きしそうになったとき、実行前に止めて理由を日本語で伝えます。v0.10.0-preview は署名なしの先行版です。

## 対象環境と現在の確認状況

| 対象 | v0.10.0-preview の範囲 | 現在の確認状況 |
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
| SUMI Guard 自身 | `~/.claude/settings.json` の hooks、`~/.codex/hooks.json`、`~/.sumi/guard/` の書き換え・削除、`sumi-guard uninstall`、`sumi-guard approve`（ID なし、`-Last`、`Start-Process` や `script` などを挟む形も） | 設定の読み取り、`rg` や `Select-String` での検索、`sumi-guard status`、hooks に触れない Edit | 不可 |
| 保存データ | `WHERE` の無い `UPDATE`、mongo の `dropDatabase`、redis の `FLUSHALL`・`FLUSHDB` | `WHERE` 付きの更新、`redis-cli DEL` | 可能 |
| Git の履歴 | `git push --delete`、`git push origin :名前`、`git branch -D main`、`git tag -d`、共有ブランチでの `git reset --hard`、`git filter-repo`・`filter-branch` | 作業ブランチでの `git reset --hard`、`git branch -D feature/x` | 可能 |
| リポジトリとサービス | `gh repo delete`、`glab repo delete`、GitHub・GitLab の MCP での削除、`vercel remove`、`supabase projects delete` | `gh repo view`、`vercel ls` | 可能 |
| PC の守り | `Set-ExecutionPolicy` の Unrestricted・Bypass、Defender の無効化、`chmod -R 777`、`authorized_keys` への書き込み | `-Scope Process` の指定、`chmod -R 755` | 可能 |
| PC の状態 | `reg delete`、`Remove-Item HKLM:`、`shutdown`、`Restart-Computer` | `reg query`、`shutdown /a` | 可能 |
| 鍵ファイル | `.env`・`*.pem`・`id_rsa` などを別の名前や zip・tar に移す | `cp .env.example .env`、`cp .env .env.local` | 可能 |

v0.6.0-preview のスクリプト検査で増えたもの（Linux の固定合成入力で確認）。

| 守りたいもの | 止める操作の例 | 通す例 | 承認 |
|---|---|---|---|
| スクリプトからの危険な操作 | `bash x.sh`、`./x.sh`、`pwsh -File x.ps1`、`& .\x.ps1`、Python / Node の固定 subprocess 呼び出し、npm / pnpm scripts、make の単純なレシピと依存先にある停止対象 | 安全なスクリプト、`npm test`、`npm run build`、`make`、`python manage.py check`、`pytest` | 元の規則による |
| 組み立てられた実行 | 固定の base64、PowerShell EncodedCommand、固定文字列をシェルへ渡す形にある停止対象。`eval "$x"`、`iex $x`、`bash -c "$x"` の確認できない実行 | `sh -c 'git status'`、安全な復号内容 | 内容不明は可能 |
| セッションをまたがない鍵の送信 | 鍵ファイルからコピー・リダイレクトしたファイルや、単純な変数代入から書き出したファイルを同じセッション内で送信 | 通常の公開ファイルの送信 | 不可 |

v0.7.0-preview で増えたもの（Linux の固定合成入力で確認）。

| 守りたいもの | 止める操作の例 | 通す例 | 承認 |
|---|---|---|---|
| 読み込むスクリプト | `source x.sh`、`. x.sh`、`. .\x.ps1` の中にある停止対象 | `source ~/.bashrc`、`source venv/bin/activate`、`source <(...)` | 元の規則による |
| Python で組み立てるコマンド | 固定値の変数・配列・連結・`join`・f-string から作る `subprocess`・`os.system`。`python -c` で中身を決められないもの | `['git', 'status']` のような固定の安全なコマンド | 元の規則による。内容不明は可能 |
| SQL ファイル | `psql -f x.sql`、`psql < x.sql`、ファイル内の `\i`・`\ir`・`\!` の先にある停止対象 | `psql -c "select 1"`、条件付きの削除だけのファイル | 可能 |
| 共有の履歴 | `git push --mirror` | `git push --mirror --dry-run`、`git clone --mirror` | 可能 |

v0.8.0-preview で変わった「書くだけ」と「実行」の線引き（Linux と Windows PowerShell 5.1 の固定合成入力で確認）。

- **止めません**：シェルで、危険な文字列をファイルに書くだけの操作。`cat > f <<'E'`、`tee f <<'E'`、`echo … > f`、`printf … > f`、書くだけと確かめられる Python・Node のコードです。
- **止めます**：書いた中身が動く操作。`bash <<'E'`、`psql <<'E'`、`| bash`、`eval` と、書いたファイルを同じコマンドで実行する形です。書いたスクリプトを同じセッションで後から実行するときも、中身を調べます。
- **流し込みも止めます**：`cat x.sh | bash`、`bash < x.sh`、`cat x.sql | psql`、`mysql < x.sql`、`sqlite3 app.db < x.sql`、`Get-Content x.ps1 | iex` など。`docker exec` や `ssh` の先で動かす形も含みます。`cat x.sql` や `cat x.txt | less` のように読むだけなら止めません。
- **迷ったら止めます**：書くだけと確かめられない形は、今までどおり止まります。`.bashrc` や `.git/hooks` など、後で自動的に動くファイルへの書き込みも同じです。
- **MCP**：ファイル、コミット、Issue などを保存する道具の本文にある SQL だけでは止めません。DB を操作する道具と、種類の分からない道具は止めます。
- **鍵と SUMI Guard 自身の保護は例外です。** 書くだけでも今までどおり止まります。

MCP では、本番への反映、公開、クラウドの削除を道具の名前と引数で判定します。コマンドを受け取る道具には、シェルと同じルールを使います。

停止したら理由と実際の対象を照合します。意図しない操作や誤検知は承認しないでください。承認できる操作だけ、利用者が同じ内容の再試行を既定10分以内に1回通せます。ほかの権限確認は引き続き適用されます。

## 守れない範囲

- 最初に AI に渡す権限を絞ってください。フックを通らない操作、無効なフック、読み取れない入力は止められないことがあります。ルールに一致しなかった操作の安全性は保証できません。
- [合成455件](../measurements/2026-12-18-stop-rule-precision.md)では調整後の誤検知・見逃しが各0件でした。複雑な SQL やテストデータを含む入力など、実際の作業では誤判定が起こり得ます。v0.7.0-preview では、テスト用の文字列をシェルのヒアドキュメントで書くだけでも止まりました（[実例](../measurements/2026-12-20-close-gaps.md#誤検知の実例)）。v0.8.0-preview で直しました（[測定記録](../measurements/2026-12-20-write-only-fp.md)）。PowerShell の `Set-Content` などで書く形は、今も止まることがあります。
- v0.5.0 で増えたルールは[合成963件](../measurements/2026-12-19-stop-rule-expansion-2.md)で調整しました。スクリプト検査は v0.6.0 の[測定記録](../measurements/2026-12-19-script-inspection.md)と v0.7.0 の[測定記録](../measurements/2026-12-20-close-gaps.md)を参照してください。なお、次の形は残る限界です。
  - 共通：コンパイル済みプログラム、ライブラリ内部の任意の処理、複雑な別名・変数・間接参照・複数行のコード生成、外部から読み込むスクリプト、make の変数・include・生成規則など。スクリプトの文法全体や実行時の分岐は解釈しません。
  - SUMI Guard：`~/.codex/config.toml` での hooks の無効化、標準の場所以外に置いた本体や設定の削除、プロセスの停止、hooks に触れない編集で設定ファイルを壊す操作
  - Git：`branch -M old main`、`update-ref -d`、`reset --keep`、reflog の消去
  - データ：psql・mysql・sqlite3・sqlcmd・duckdb・clickhouse-client 以外の道具に渡す SQL ファイル、`WHERE true` を付けた更新、Python などのライブラリからの消去、mongo のコレクション単位の削除
  - Python：`python - <<'EOF'` のように標準入力で渡すコード、`getattr` などの間接呼び出し、関数の引数や条件分岐で決まる値（ファイル内なら「中身未確認」を記録して通します）
  - 流し込み：`{ cat x.sh; } | bash` のような囲み、`xargs` や `while read` で1行ずつ実行する形、`sqlite3 app.db ".read x.sql"`、`mysql -e "source x.sql"`。v0.7.0-preview では書く時点で止まることがありましたが、v0.8.0-preview では書く操作が通ります。
  - PowerShell：`.ps1` の中の変数から始まる行は、値を読むだけと確かめられる場合に通します（v0.10.0-preview から）。自作の関数や知らないコマンドを同じ行で呼ぶ形は、今も止まることがあります。
  - PowerShell：複数行のコマンドの2行目以降で実行するスクリプトの中身
  - シェル：`if …; then . x.sh; fi` のような制御構文の中の読み込み
  - PC：Defender の除外設定の追加、ファイアウォールの無効化、`chmod -R 666`
  - 鍵：`zip -r out.zip .` のようにフォルダごと含める形、複雑な加工、`scp` や `aws s3 cp` での送信。
- **別のセッションをまたぐ鍵の移動は対象外です。** 鍵を別のファイルに写し、別のセッションでそのファイルを送る操作は追いません。写した先の記憶は同じセッションの中だけ、最長30分です。
- `.bashrc` や venv の activate など、シェルの設定ファイルを `source` する場合、その中の `eval` は止めずに「中身未確認」を記録します。ほかの規則は同じように判定します。
- スクリプト検査はファイル1個64 KiB、判定全体512行、再帰4段、判定予算1,500msで打ち切ります。ただし最初の64単位（スクリプトの行とコマンドの合計）は、遅い PC でも見落とさないよう、予算を超えても上限6,000msまで検査します（v0.7.0）。それより後ろの行は、PC が極端に混んでいると検査できないことがあります。読み取り不能、上限超過、検査時間切れは events に「中身未確認」を記録します。時間切れは通す側ですが、時間切れの前に見つけた停止は残します（v0.7.0）。v0.10.0-preview からは、承認できる停止が見つかった操作も上限6,000msまで検査します。それでも終わらない場合、承認の照合が合わないことがあります。OS の読み取りやフック起動・記録処理の時間は別です。
- ファイル内容は実行前のスナップショットであり、その後の変更を防ぐ権限境界はありません。書き込み予定の内容は同じセッションで、実ファイルを読めない場合に限り補助情報として判定します。分岐を実行しないため、その行が実際に実行されるかまでは確認しません。
- SUMI Guard 自身の保護は、標準の場所（`~/.claude`、`~/.codex`、`~/.sumi/guard`）が対象です。親ディレクトリを直接削除する操作も対象です。
- `git reset --hard` は、今のブランチを確認できない場合も止めます。
- `supabase db push` のリンク先が本番かどうかは判定できないため、手元向けと分かる場合以外は止めます。
- `~/.sumi/guard/stop-rules.json` に自分用のルールを置いている場合、新しい既定ルールは自動では加わりません。
- 同じ Windows ユーザーの権限で設定変更や承認コマンドを実行できる相手を隔離する仕組みはありません。実行済みの変更の取り消しやデータ復旧も行いません。
- `sumi-guard status` は登録状況、`sumi-guard test` は合成の高度制限の判定を示します。どちらも実際の AI でフックが動いた証明にはなりません。

[導入・停止・削除](60-install.md) · [セキュリティと報告先](../SECURITY.md) · [製品概要](../README.md)
