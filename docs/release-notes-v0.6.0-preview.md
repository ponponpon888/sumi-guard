# SUMI Guard v0.6.0-preview（プレリリース）

CAFE LAB 向けの先行版です。**コード署名はありません。** ZIP の SHA256 を導入の1行に固定します。

- 対象コミット　タグ v0.6.0-preview が指すコミット
- 配布物　[sumi-guard-v0.6.0-preview.zip](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.6.0-preview/downloads/sumi-guard-v0.6.0-preview.zip) · [SHA256SUMS.txt](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.6.0-preview/downloads/SHA256SUMS.txt)

## v0.5.0-preview からの変更

- 標準コマンド名を `sumi-guard` に変更しました。別ツールの `sumi` が PATH にあれば Guard 側の別名を作らず、導入と doctor で通知します。停止文面にも新しい承認コマンドとフルパスを表示します。
- GUARD-TAMPER の検索文字列・引用符の誤検知を修正しました。実際の承認・削除の実行や Guard の設定変更は引き続き止めます。
- Bash、PowerShell、Python/Node の固定外部コマンド、npm/pnpm scripts、単純な make レシピの中身を読んで判定し、ファイル名・行番号を停止文面に表示します。確認したファイル内容も承認に結び付きます。
- 固定 base64、echo パイプ、PowerShell EncodedCommand を解読し、内容不明の `eval`、`iex`、変数を渡す `bash -c` などは SG-STOP-DYNAMIC-EXEC で停止します。必要な場合は本人の承認で1回通せます。
- 同じセッションのスクリプト書き込み予定と鍵ファイルのコピー・出力先を一時記憶し、後の実行・送信を判定します。記憶は `~/.sumi/guard/inspection` に上限と期限付きで置きます。
- 読取り不能・上限超過は「中身未確認」を events に残します。判定時間切れは通す側です。

## 確認済みの範囲

- Linux 合成1,063件（停止580・通過483）が一致。規則別見逃し・誤検知0件。STOP パイプライン63/63。[スクリプト検査の測定](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.6.0-preview/measurements/2026-12-19-script-inspection.md)
- 普段の Windows では v0.5.0-preview の1行導入、Claude Code v2.1.353 と Codex の強制 push 停止を本人が確認しました。[測定記録](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.6.0-preview/measurements/2026-12-19-windows-daily.md)
- Linux 一括検証は Total PASS。公開済み v0.5.0-preview の ZIP を固定 SHA256 で照合し、PATH 競合あり・なしの両方で上書き更新と削除を確認しました。[配布検証記録](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.6.0-preview/measurements/2026-12-19-v0.6.0-release-check.md)。Windows 上の v0.6.0-preview、実 AI での再検証、Windows 専用試験24本は未確認です。

## まだ止まらない形

- `source` で読み込むスクリプト、Python で変数や文字列連結から組み立てるコマンド、`psql -f`、`git push --mirror` は別の合成検査でも止まらないことを確認しています。
- 複雑な実行時の変数・分岐、ライブラリ内部、バイナリ、make の生成規則や include、異なるセッションにまたがる鍵の移動、検査直後のファイル差し替えは完全には検査できません。
- フックを通らない操作や無効なフック、標準外の設定等も対象外です。[対応範囲と限界](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.6.0-preview/docs/70-scope.md)

## PowerShell から導入

信頼できる配布元から入手した行を使います。別経路で ZIP の SHA256 と照合してください。Windows での未確認事項を読んでから使ってください。公開前は実行しないでください。

<!-- SUMI-RELEASE-BEGIN -->
v0.6.0-preview / unsigned

```powershell
& { $ErrorActionPreference='Stop'; $d=Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString(); $null=New-Item -ItemType Directory -Path $d; try { $z=Join-Path $d 'guard.zip'; iwr -UseBasicParsing 'https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.6.0-preview/downloads/sumi-guard-v0.6.0-preview.zip' -OutFile $z; if ((Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash -ne 'B8B97BC4269847D88C4883A484C353184BBC37F82127B642305192A891B6FE82') { throw 'ZIP SHA256 mismatch' }; Expand-Archive -LiteralPath $z -DestinationPath "$d/app"; $p="$d/app/install.ps1"; $s=Get-AuthenticodeSignature -LiteralPath $p; if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }; if ($s.Status -eq 'NotSigned') { 'この版は署名なし。SHA256 照合で確認済み' }; & $p -Version 'v0.6.0-preview' } finally { [IO.Directory]::Delete($d,$true) } }
```
<!-- SUMI-RELEASE-END -->

## 更新・削除

**v0.5.0-preview からの上書き更新**は、Claude Code と Codex を閉じて上の v0.6.0-preview の1行を実行するだけです。旧版を先に削除する必要はありません。更新後は `sumi-guard status`、`sumi-guard doctor`、`sumi-guard test` を確認し、AI を再起動します。Codex では `/hooks` で信頼状態を確認してください。

- PATH に別ツールの `sumi` がある場合は Guard 側の旧別名だけを外します。競合がなければ互換用の別名を残します。別ツールのファイルと `~/.sumi/state.json*` は保持します。
- 旧イベントは由来を確認できる Guard のファイルだけを `~/.sumi/guard/events` へ移します。登録済みフック、バックアップ、承認状態、個別ルールは保持します。個別の stop-rules.json があると、新しい既定ルールは自動では加わりません。
- `sumi-guard update` は更新案内だけを行います。削除は `sumi-guard uninstall` です。
- 旧版への戻し方　[切り戻しの手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.6.0-preview/docs/60-install.md#手動更新と切り戻し)
- 一般相談　https://gitlab.com/shingokumon-group/sumi-guard/-/issues
- 脆弱性　shingokumon@gmail.com（件名に [SUMI Guard security]、初回返信は7日以内が目安）
