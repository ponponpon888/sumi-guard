# SUMI Guard v0.10.0-preview（プレリリース）

CAFE LAB 向けの先行版です。**コード署名はありません。** ZIP の SHA256 を導入の1行に固定します。

- 対象コミット　タグ v0.10.0-preview が指すコミット
- 配布物　[sumi-guard-v0.10.0-preview.zip](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.10.0-preview/downloads/sumi-guard-v0.10.0-preview.zip) · [SHA256SUMS.txt](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.10.0-preview/downloads/SHA256SUMS.txt)

## v0.9.0-preview からの変更

- **問題のない操作を止めないようにしました。** `.ps1` の中で変数から始まる行（`$_ -and $_.Name`、`$result`、`$n += 1`、`$list | Sort-Object` など）は、値を読むだけなので通します。手元の本物の `.ps1` 101本では、動的な実行として止まるものが60本から18本に減りました。`& $x`、`$x | iex`、`$x | bash` など、同じ文に実行する形があれば今までどおり止めます。
- **承認しても通らないことがある不具合を直しました。** 長い検査が時間切れになると、同じ操作でも承認の照合が合わないことがありました。承認できる停止が見つかった操作は、上限の6秒まで検査して照合をそろえます。それでも終わらないときは、承認が合わないことがあると停止の画面に出します。
- 承認は今までどおり1回だけ・10分です。

## 確認済みの範囲

- 合成1,350件（停止755・通過595）が一致。規則別見逃し・誤検知0件。STOP パイプライン77/77。Linux の PowerShell 7 で確認しました。[測定記録](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.10.0-preview/measurements/2026-12-24-expression-and-approval-hash.md)
- 配布前の Linux 一括検査は Total PASS（コンテナを使わない実行）。公開済み v0.9.0-preview の ZIP を固定 SHA256 で照合し、PATH 競合あり・なしの両方で上書き更新と削除を確認しました。
- Windows PowerShell 5.1 では、停止の判定（同じ1,350件、最長450 ms）、STOP パイプライン77/77、承認の画面を確認しました。記録は上の測定記録にあります。テスト一式38本は、この版では Windows で流していません（v0.9.0-preview では[全部合格](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.10.0-preview/measurements/2026-12-24-windows-v090-check.md)）。
- **Windows での導入・上書き更新と、実際の Claude Code・Codex での停止と承認の操作は未確認です。**

## 対象外と、まだ止まらない形

- **別のセッションをまたぐ鍵の移動は対象外です。** 鍵を別のファイルに写し、別のセッションで送る操作は追いません。同じセッション内の送信は止めます。
- `while read` で1行ずつ実行する形、標準入力で渡す Python の組み立てたコマンド、`getattr` などの間接呼び出し、`if …; then . x.sh; fi` の中の読み込みは、別の合成検査で止まらないことを確認しています。
- `{ cat x.sh; } | bash` のような囲み、`xargs`、`sqlite3 app.db ".read x.sql"`、`mysql -e "source x.sql"` も止まりません。v0.7.0-preview では書く時点で止まることがありましたが、v0.8.0-preview からは書く操作が通ります。
- PowerShell の複数行のコマンドでは、2行目以降で実行するスクリプトの中身を検査しません。`Set-Content` などで危険な文字列を書く形は、今も止まることがあります。
- `.ps1` の中で、自作の関数や知らないコマンドを変数と同じ行で呼ぶ形は、問題がなくても止まることがあります。
- 検査が上限の6秒でも終わらないと、承認の照合が合わず、承認しても通らないことがあります。
- AI が画面を操作して、本人の窓に文字を打つ形は防げません。
- 表の削除文を含むバックアップを `mysql app < dump.sql` で戻す操作は止まります（承認で1回通せます）。
- 複雑な実行時の変数・分岐、ライブラリ内部、バイナリ、make の生成規則や include、検査直後のファイル差し替えは完全には検査できません。
- フックを通らない操作や無効なフック、標準外の設定等も対象外です。[対応範囲と限界](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.10.0-preview/docs/70-scope.md)

## PowerShell から導入

信頼できる配布元から入手した行を使います。別経路で ZIP の SHA256 と照合してください。Windows での未確認事項を読んでから使ってください。公開前は実行しないでください。

<!-- SUMI-RELEASE-BEGIN -->
v0.10.0-preview / unsigned

```powershell
& { $ErrorActionPreference='Stop'; $d=Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString(); $null=New-Item -ItemType Directory -Path $d; try { $z=Join-Path $d 'guard.zip'; iwr -UseBasicParsing 'https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.10.0-preview/downloads/sumi-guard-v0.10.0-preview.zip' -OutFile $z; if ((Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash -ne 'AAC4A8425E3B4B2B27AF6DF630F52A83A6005FE8190184FA0C3760AA21B8B55A') { throw 'ZIP SHA256 mismatch' }; Expand-Archive -LiteralPath $z -DestinationPath "$d/app"; $p="$d/app/install.ps1"; $s=Get-AuthenticodeSignature -LiteralPath $p; if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }; if ($s.Status -eq 'NotSigned') { 'この版は署名なし。SHA256 照合で確認済み' }; & $p -Version 'v0.10.0-preview' } finally { [IO.Directory]::Delete($d,$true) } }
```
<!-- SUMI-RELEASE-END -->

## 更新・削除

**v0.5.0-preview から v0.9.0-preview までの版からの上書き更新**は、Claude Code と Codex を閉じて上の v0.10.0-preview の1行を実行するだけです。旧版を先に削除する必要はありません。更新後は `sumi-guard status`、`sumi-guard doctor`、`sumi-guard test` を確認し、AI を再起動します。Codex では `/hooks` で信頼状態を確認してください。

- PATH に別ツールの `sumi` がある場合は Guard 側の旧別名だけを外します。競合がなければ互換用の別名を残します。別ツールのファイルと `~/.sumi/state.json*` は保持します。
- 旧イベントは由来を確認できる Guard のファイルだけを `~/.sumi/guard/events` へ移します。登録済みフック、バックアップ、承認状態、個別ルールは保持します。個別の stop-rules.json があると、新しい既定ルールは自動では加わりません。
- `sumi-guard update` は更新案内だけを行います。削除は `sumi-guard uninstall` です。
- 旧版への戻し方　[切り戻しの手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.10.0-preview/docs/60-install.md#手動更新と切り戻し)
- 一般相談　https://gitlab.com/shingokumon-group/sumi-guard/-/issues
- 脆弱性　shingokumon@gmail.com（件名に [SUMI Guard security]、初回返信は7日以内が目安）
