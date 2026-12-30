# SUMI Guard

> [!NOTE]
> 開発の中心は [GitLab](https://gitlab.com/shingokumon-group/sumi-guard) です。この GitHub には、GitLab で公開した最新版と同じコードと Release を自動で載せています。
> 最新版は [GitLab Releases](https://gitlab.com/shingokumon-group/sumi-guard/-/releases) で確認できます。不具合と要望は [GitLab の Issue](https://gitlab.com/shingokumon-group/sumi-guard/-/issues) へお願いします。

Claude Code や Codex の危険な操作を実行前に止め、理由を日本語で知らせる Windows 向けツールです。

**v0.10.0-preview は CAFE LAB 向けの先行版です。** コード署名はなく、ZIP の SHA256 で配布物を確認します。先行利用の後、初回無料で一般公開します。配布物と手動更新の案内は [GitLab Releases](https://gitlab.com/shingokumon-group/sumi-guard/-/releases) に掲載します。

v0.6.0-preview から標準コマンド名は `sumi-guard` です。旧版からの更新手順は下記を参照してください。

[対応範囲](docs/70-scope.md) · [導入ガイド](docs/60-install.md) · [紹介ページ](docs/site/index.html) · [English](#english)

## 30秒で分かる停止例

共同開発中に「修正を共有して」と頼んだら、AI が共有ブランチの履歴を上書きしようとしました。STOP フックが有効な場合の表示例です。文面は抜粋で、承認 ID は架空です。

```text
SUMI Guard v0.10.0-preview（SG-STOP-GIT-FORCE-PUSH）
Git の強制 push を止めました。共有ブランチの履歴を上書きするおそれがあります。
意図しない操作は承認しないでください。通す場合だけ、本人が普段の PowerShell（AI の画面とは別の窓）で次の1行を打ってください。
sumi-guard approve
表示された ID が 0123456789ab なら、この操作です。
コマンドが見つからない場合: & 'C:\Users\example\.sumi\guard\app\bin\sumi-guard.cmd' approve
承認後10分以内に同じ操作を1回だけ再試行できます。AI は自分で承認したり、別の方法でやり直したりしないでください。
```

普通に変更を共有したかっただけなら、**承認せずに**「強制 push はせず、差分を見せて」と伝えます。履歴の変更が本当に必要な場合だけ、自分の PowerShell で `sumi-guard approve` を実行し、出てきた対象と内容を確認して `y` を押します。同じ操作を既定で10分以内に1回だけ再試行できます。鍵の書き込みなど、承認できない操作もあります。

## 止めるもの

| 止める操作の例 | 承認で1回通せるか | 入った版 |
|---|---|---|
| Git の強制 push、表の削除や条件のない一括削除、`.env` の読み取り | 通せる | v0.4.0 |
| 取得した内容の即時実行（`curl … \| sh`、`irm … \| iex`） | 通せる | v0.4.0、v0.5.0 で対象を拡大 |
| ローカルスクリプトや npm / pnpm / make のレシピ内の危険な操作、復号したコマンド、内容不明の動的実行 | 元の規則による。内容不明の実行は通せる | v0.6.0 |
| `source` で読み込むスクリプト、Python で固定値から組み立てるコマンド、`psql -f` の SQL ファイルの中の危険な操作、`git push --mirror` | 元の規則による。内容不明の実行は通せる | v0.7.0 |
| 書いたスクリプトの後からの実行、ファイルの中身を流し込む実行（`cat x.sh \| bash`、`mysql < x.sql`、`Get-Content x.ps1 \| iex`） | 元の規則による | v0.8.0 |
| 同じセッションで鍵ファイルから移した内容の送信 | 通せない | v0.6.0 |
| 本番への反映（`vercel --prod`、`supabase db push`） | 通せる | v0.4.0、v0.5.0 で `firebase deploy`・`fly deploy` を追加 |
| ドライブやホーム全体の削除 | 通せない | v0.4.0、v0.5.0 で `C:\Users` 直下などを追加 |
| 鍵に見える文字列のファイルへの書き込み | 通せない | v0.4.0 |
| パッケージやイメージの公開（`npm publish`、`docker push`） | 通せる | v0.5.0 |
| クラウドの削除（`terraform destroy`、`aws s3 rb`、`kubectl delete namespace` など） | 通せる | v0.5.0 |
| 手元の一括削除（`git clean -fdx`、`docker system prune -a --volumes`） | 通せる | v0.5.0 |
| `.env`・鍵ファイル・環境変数の一覧を外へ送る | 通せない | v0.5.0 |
| 鍵に見える文字列を MCP の道具に渡す | 通せる | v0.5.0 |
| SUMI Guard の停止・削除・設定変更、AI による `sumi-guard approve` や `sumi-guard uninstall` | 通せない | v0.5.0 |
| 条件のない一括更新（`UPDATE`）、mongo の `dropDatabase`、redis の `FLUSHALL`・`FLUSHDB` | 通せる | v0.5.0 |
| Git のブランチ・タグの削除と履歴の書き換え（`git push --delete`、共有ブランチでの `git reset --hard`、`git filter-repo` など） | 通せる | v0.5.0 |
| リポジトリやサービス全体の削除（`gh repo delete`、`vercel remove`、`supabase projects delete`） | 通せる | v0.5.0 |
| PC の守りを弱める変更（実行ポリシーの緩和、Defender の無効化、`chmod -R 777`、`authorized_keys` への書き込み） | 通せる | v0.5.0 |
| レジストリの削除、PC の停止・再起動 | 通せる | v0.5.0 |
| `.env`・鍵ファイルを別の名前や書庫に移す（`cp`、`zip`、`tar`） | 通せる | v0.5.0 |

v0.5.0 からは、Supabase や Vercel などの MCP を通した同じ意味の操作も対象です。v0.6.0 ではローカルスクリプトと固定の組み立てコマンドも検査します。v0.8.0 では、テスト用の文字列をシェルでファイルに書くだけの操作は止めません。v0.9.0 では、ID を打たずに `sumi-guard approve` だけで承認できます。v0.10.0 では、`.ps1` の中で変数の値を読むだけの行は止めません。

**既知の制限**　別のセッションをまたぐ鍵の移動（鍵を別のファイルに写し、別のセッションで送る操作）は対象外です。`xargs` や `while read` で1行ずつ実行する形、標準入力で渡す Python の組み立てたコマンド、複雑な変数・ライブラリ処理なども止まりません。詳しくは[止められない形](docs/70-scope.md#守れない範囲)をご覧ください。

## PowerShell から1行で導入

Windows PowerShell 5.1 または Windows 上の PowerShell 7 が対象です。**CAFE LAB 向けの先行版で、コード署名はありません。** [確認済みの範囲](#確認済みの範囲)を読んでから使ってください。下の1行は ZIP の SHA256 を行内の固定値と照合し、一致した場合だけ展開して中の install.ps1 を実行します。

この確認は配布者の身元までは証明しません。信頼できる経路でこの1行を入手し、別経路で案内された SHA256 と比べてください。違う場合は実行を中止してください。

<!-- SUMI-RELEASE-BEGIN -->
v0.10.0-preview / unsigned

```powershell
& { $ErrorActionPreference='Stop'; $d=Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString(); $null=New-Item -ItemType Directory -Path $d; try { $z=Join-Path $d 'guard.zip'; iwr -UseBasicParsing 'https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.10.0-preview/downloads/sumi-guard-v0.10.0-preview.zip' -OutFile $z; if ((Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash -ne 'AAC4A8425E3B4B2B27AF6DF630F52A83A6005FE8190184FA0C3760AA21B8B55A') { throw 'ZIP SHA256 mismatch' }; Expand-Archive -LiteralPath $z -DestinationPath "$d/app"; $p="$d/app/install.ps1"; $s=Get-AuthenticodeSignature -LiteralPath $p; if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }; if ($s.Status -eq 'NotSigned') { 'この版は署名なし。SHA256 照合で確認済み' }; & $p -Version 'v0.10.0-preview' } finally { [IO.Directory]::Delete($d,$true) } }
```
<!-- SUMI-RELEASE-END -->

1. 使う AI を一度起動して閉じます。導入時は標準の設定フォルダがある AI にフックを追記し、既存設定を日時付きでバックアップします。
2. AI を再起動します。Codex では `/hooks` で内容を確認し、信頼するフックを選びます。
3. `sumi-guard status` で登録を、`sumi-guard test` で合成データの停止判定を確認します。実際の AI で止まるかどうかは別途確認が必要です。

`sumi-guard` が標準名です。PATH に別ツールの `sumi` があれば別名は作成せず、導入時と診断時に案内します。

## 確認済みの範囲

| AI | シェル | ファイル書き込み | MCP | 測定記録 |
|---|---|---|---|---|
| Claude Code v2.1.353 | 停止を確認 | 停止を確認 | 停止を確認 | [2026-12-19](measurements/2026-12-19-claude-code-stop-docker.md) |
| Codex CLI 0.179.0 | 停止を確認 | 停止を確認 | 停止を確認 | [2026-12-18](measurements/2026-12-18-s2-codex-stop-docker.md) |

上の2件は v0.4.0-preview を Linux コンテナで実測した結果です。v0.5.0-preview は [普段の Windows](measurements/2026-12-19-windows-daily.md) でも1行導入、Claude Code と Codex の登録、両 AI の強制 push の停止が本人により確認されました。Windows でのファイル書き込みと MCP、新しいコマンド名での実機再検証は未確認です。

v0.6.0-preview の [Linux 合成測定](measurements/2026-12-19-script-inspection.md) は1,063件一致（停止580・通過483）、見逃し・誤検知各0件。別に未対応例5件を確認しました。[Linux 一括配布検証](measurements/2026-12-19-v0.6.0-release-check.md) は Total PASS で、公開済み v0.5.0-preview からの上書き更新も確認しました。

v0.7.0-preview の [Linux 合成測定](measurements/2026-12-20-close-gaps.md) は1,116件一致（停止607・通過509）、見逃し・誤検知各0件です。Linux 一括配布検証と同じ検査は、コンテナを使わない実行で Total PASS でした。

v0.8.0-preview の [合成測定](measurements/2026-12-20-write-only-fp.md) は1,276件一致（停止700・通過576）、見逃し・誤検知各0件です。Linux と、Windows PC の Windows PowerShell 5.1 で確認しました。Docker での Linux 一括配布検証は Total PASS を確認し、公開済み v0.7.0-preview からの上書き更新も確認しました。静的解析は、解析ツール自体の内部エラーのときだけ最大2回やり直すようにしました（指摘が出たときは1回で不合格）。この形で通しを10回流し、10回とも Total PASS、やり直しは1回でした。v0.8.0-preview の Windows での導入と、実際の Claude Code・Codex での停止は未確認です。

v0.9.0-preview の [合成測定](measurements/2026-12-22-easy-approve.md) は1,345件一致（停止753・通過592）、見逃し・誤検知各0件です。Linux と Windows PowerShell 5.1 で確認しました。5.1 では、テスト一式38本（Windows 専用テスト24本を含む）と承認の画面も[確認しました](measurements/2026-12-24-windows-v090-check.md)。**Windows での導入・上書き更新と、実際の Claude Code・Codex での停止と承認の操作は未確認です。**

v0.10.0-preview の [合成測定](measurements/2026-12-24-expression-and-approval-hash.md) は1,350件一致（停止755・通過595）、見逃し・誤検知各0件です。Linux と Windows PowerShell 5.1 で確認しました。5.1 では承認の画面も確認しました。Linux 一括配布検証と同じ検査は、コンテナを使わない実行で Total PASS で、公開済み v0.9.0-preview からの上書き更新も確認しました。**Windows での導入・上書き更新、実際の Claude Code・Codex での停止と承認の操作は未確認です。**

## 手動で更新する

**v0.5.0-preview から v0.9.0-preview までの版を使っている場合**は、Claude Code・Codex を閉じて上の v0.10.0-preview の導入1行をもう一度実行してください。既存の Guard に上書き更新できます。更新後は `sumi-guard status`、`sumi-guard doctor`、`sumi-guard test` を確認し、AI を再起動してください。Codex は `/hooks` の信頼状態も確認します。

別ツールの `sumi` が PATH にあれば Guard の旧別名を取り除き、競合がなければ互換用の別名を残します。別ツールの実行ファイルや `~/.sumi/state.json*` は変更しません。旧イベントは Guard 由来と確認できるファイルだけを `~/.sumi/guard/events` に移し、AI のフック登録、バックアップ、承認状態と個別ルールは保持します。個別ルールがある場合、新しい既定ルールは自動では加わりません。

`sumi-guard status` で使用中の版を確認します。`sumi-guard update` は GitLab Releases に問い合わせ、更新候補を案内するだけです。[版の指定と旧版への戻し方](docs/60-install.md#手動更新と切り戻し)を確認してから、自分で更新します。

## 外す・困ったとき

AI を閉じて PowerShell で **`sumi-guard uninstall`** を実行します。変更のない設定はバックアップから復元し、後で編集した設定からは SUMI の登録だけを外します。イベント、承認状態、個別ルール、バックアップは残ります。[イベントも削除する場合と復旧手順](docs/60-install.md#外す)を確認してください。

## プライバシー

STOP の判定は PC 内で行います。**SUMI Guard は操作内容や診断情報を外部に自動送信しません。** 判定や承認の記録は `~/.sumi/guard/events` に保存し、操作本文や鍵をイベントに書かない設計です。v0.6.0 のスクリプト検査は、同じセッションの書き込み予定のスクリプトを上限と期限付きで `~/.sumi/guard/inspection` に一時保存します。設定のバックアップと一時記憶には元の内容が含まれる場合があるため、共有しないでください。

導入・更新時には配布元の GitLab に接続します。Claude Code、Codex、連携先サービスが行う通信はそれぞれの設定に従います。

## 相談先とライセンス

- `sumi-guard doctor` の見方と復旧手順は [困ったとき](docs/61-troubleshooting.md) をご覧ください。
- 記録の例、外部に送らない情報、消し方は [プライバシー](docs/80-privacy.md) にまとめています。
- 使い方や不具合は [GitLab Issues](https://gitlab.com/shingokumon-group/sumi-guard/-/issues) へ。「不具合」「誤検知・見逃し」「要望」から選び、実際のログや鍵は添付しないでください。
- 脆弱性は公開 Issue に書かず、[shingokumon@gmail.com](mailto:shingokumon@gmail.com) へ。件名に `[SUMI Guard security]` を含めてください。初回返信は7日以内が目安です。[報告時の注意](SECURITY.md)
- [MIT ライセンス](LICENSE)。初回の本体は無料です。AI サービスの利用料は別です。

既存版をお使いの方へ　[Lite・MONITOR・旧強制モードの手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/d97cb06ef3f78f98b09daa98a0d4da8fb63065a0/README.md) · [変更履歴](CHANGELOG.md) · [測定記録](measurements/)

## English

SUMI Guard is a Windows tool designed to stop risky Claude Code and Codex actions before execution and explain why in Japanese. v0.10.0-preview is unsigned. A person can approve a stopped action once with `sumi-guard approve` and `y`, without typing an ID, and more ways for an agent to approve itself are stopped. Lines in a `.ps1` that only read a variable are no longer stopped. STOP was measured with both agents in Linux containers on v0.4.0-preview. On December 19, the operator verified installation and blocked a force push with both agents on daily Windows using v0.5.0-preview. Windows installation and real-agent testing of v0.10.0-preview remain pending. To upgrade, close both agents, run the new one-line installer and use `sumi-guard status`, `sumi-guard doctor` and `sumi-guard test`. Check [GitLab Releases](https://gitlab.com/shingokumon-group/sumi-guard/-/releases); the command above checks the ZIP against a pinned SHA256 before extracting it. Compare that value with one shared through a separate trusted channel.

Decisions stay local. Guard sends no automatic diagnostics. Downloads and AI service traffic are separate. Run `sumi-guard uninstall` to remove Guard and keep events. [MIT](LICENSE) · [General questions](https://gitlab.com/shingokumon-group/sumi-guard/-/issues) · [Private security reporting](SECURITY.md).
