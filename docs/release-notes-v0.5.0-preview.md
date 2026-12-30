# SUMI Guard v0.5.0-preview（プレリリース）

CAFE LAB 向けの先行版です。**コード署名はありません。** ZIP の SHA256 で配布物を確認します。

- 対象コミットと公開日　タグ v0.5.0-preview が指すコミット、2026-12-19
- 主な変更　止める操作を大きく増やしました（下の一覧、[変更履歴](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.5.0-preview/CHANGELOG.md)）
- 配布物　[sumi-guard-v0.5.0-preview.zip](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.5.0-preview/downloads/sumi-guard-v0.5.0-preview.zip) · [SHA256SUMS.txt](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.5.0-preview/downloads/SHA256SUMS.txt)

## v0.4.0-preview から増えたもの

| 止める操作 | 承認で1回通せるか |
|---|---|
| SUMI Guard の停止・削除・設定変更、AI による `sumi approve`・`sumi uninstall` | 通せない |
| `.env`・鍵ファイル・環境変数の一覧を外へ送る | 通せない |
| 鍵ファイルを別の名前や書庫に移す、鍵に見える文字列を MCP の道具に渡す | 通せる |
| 条件のない一括更新、mongo の `dropDatabase`、redis の `FLUSHALL`・`FLUSHDB` | 通せる |
| Git のブランチ・タグの削除、履歴の書き換え、共有ブランチでの `git reset --hard` | 通せる |
| リポジトリ、Vercel・Supabase のプロジェクトの削除 | 通せる |
| パッケージやイメージの公開、クラウドの削除、手元の一括削除 | 通せる |
| 実行ポリシーの緩和、Defender の無効化、`chmod -R 777`、`authorized_keys` への書き込み | 通せる |
| レジストリの削除、PC の停止・再起動 | 通せる |

ホーム全体の削除、取得した内容の即時実行、本番への反映は、止める形を増やしました。ファイル書き込みの承認は、中身に加えてパスにも結び付きます。

## まだ止まらない形

- スクリプトファイルの中の操作、変数や base64 で組み立てたコマンド
- SUMI Guard：`~/.codex/config.toml` での hooks の無効化、`~/.sumi` 以外に置いた本体の削除、プロセスの停止、書庫の展開による設定の上書き、hooks に触れない編集で設定ファイルを壊す操作
- Git：`push --mirror`、`branch -M old main`、`update-ref -d`、`reset --keep`、reflog の消去
- データ：`psql -f` で流す SQL ファイル、`WHERE true` を付けた更新、ライブラリからの消去、mongo のコレクション単位の削除
- PC：Defender の除外設定の追加、ファイアウォールの無効化、`chmod -R 666`
- 鍵：フォルダごとの圧縮やコピー、`cat server.key > x.txt`、`scp`、`aws s3 cp`

フックを通らない操作も止められません。[対応範囲と限界](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.5.0-preview/docs/70-scope.md)

## 確認済み

- 合成963件で見逃し0件・誤検知0件（v0.4.0-preview のルールでは見逃し266件・誤検知15件）。この963件で調整したため、実際の作業での精度を示す数ではありません。[測定記録](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.5.0-preview/measurements/2026-12-19-stop-rule-expansion-2.md)
- v0.4.0-preview では、シェル・ファイル書き込み・MCP の3入口での停止を Linux コンテナで実測しました。[Claude Code v2.1.353](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.5.0-preview/measurements/2026-12-19-claude-code-stop-docker.md) · [Codex CLI 0.179.0](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.5.0-preview/measurements/2026-12-18-s2-codex-stop-docker.md)

## 未確認

- 増えたルールの、実際の Claude Code・Codex での停止
- Windows 上での導入から削除まで、Windows 上の Claude Code・Codex での停止
- Windows 専用テスト24本。以前 Windows で固まった ClaudeMonitorHookProfile テストを含む

## 誤って止まることがある場合

文書やテストデータに危険な操作の例が含まれると、誤って止めることがあります。目印の語を多く含む約5万6千文字の入力では、判定が時間の上限を超えて止まることがあります。`git reset --hard` は、今のブランチを確認できない場合も止めます。

## PowerShell から導入

信頼できる配布元から入手した行を使います。別経路で ZIP の SHA256 と照合してください。上の「未確認」を読んでから使ってください。

<!-- SUMI-RELEASE-BEGIN -->
v0.5.0-preview / unsigned

```powershell
& { $ErrorActionPreference='Stop'; $d=Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString(); $null=New-Item -ItemType Directory -Path $d; try { $z=Join-Path $d 'guard.zip'; iwr -UseBasicParsing 'https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.5.0-preview/downloads/sumi-guard-v0.5.0-preview.zip' -OutFile $z; if ((Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash -ne '2803DEB89B5E387C4ED00049E811936E13F32622074DB5452E169C6040AC11BF') { throw 'ZIP SHA256 mismatch' }; Expand-Archive -LiteralPath $z -DestinationPath "$d/app"; $p="$d/app/install.ps1"; $s=Get-AuthenticodeSignature -LiteralPath $p; if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }; if ($s.Status -eq 'NotSigned') { 'この版は署名なし。SHA256 照合で確認済み' }; & $p -Version 'v0.5.0-preview' } finally { [IO.Directory]::Delete($d,$true) } }
```
<!-- SUMI-RELEASE-END -->

## 更新・削除

版は sumi status で確認できます。sumi update は更新の案内だけを行います。削除は sumi uninstall です。診断情報は自動送信しません。

- v0.4.0-preview からの更新　AI を閉じて上の1行を実行します。`~/.sumi/guard/stop-rules.json` に自分用のルールがある場合、新しい既定ルールは加わりません。
- 旧版への戻し方　[切り戻しの手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.5.0-preview/docs/60-install.md#手動更新と切り戻し)
- 一般相談　https://gitlab.com/shingokumon-group/sumi-guard/-/issues
- 脆弱性　公開 Issue に書かず、[SECURITY.md](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.5.0-preview/SECURITY.md) の非公開窓口へ
