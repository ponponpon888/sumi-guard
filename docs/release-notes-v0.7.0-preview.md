# SUMI Guard v0.7.0-preview（プレリリース）

CAFE LAB 向けの先行版です。**コード署名はありません。** ZIP の SHA256 を導入の1行に固定します。

- 対象コミット　タグ v0.7.0-preview が指すコミット
- 配布物　[sumi-guard-v0.7.0-preview.zip](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.7.0-preview/downloads/sumi-guard-v0.7.0-preview.zip) · [SHA256SUMS.txt](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.7.0-preview/downloads/SHA256SUMS.txt)

## v0.6.0-preview からの変更

- `source x.sh` と `. x.sh` で読み込むファイルの中身を検査します。`~/.bashrc` や venv の activate などの設定ファイルでは、中の `eval` は止めずに「中身未確認」を記録します。
- Python は、同じファイル内の固定値の変数・配列・文字列の連結を追い、`subprocess` や `os.system` に渡るコマンドを判定します。`python -c` で中身を決められないものは SG-STOP-DYNAMIC-EXEC で止めます（承認で1回通せます）。
- `psql -f`、`--file`、`<` で渡す SQL ファイルの中身を、SQL と DB 消去の規則で検査します。
- `git push --mirror` を SG-STOP-GIT-DESTRUCTIVE で止めます（承認で1回通せます）。`--dry-run` は通します。
- 検査が時間切れになっても、先に見つけた停止は残すようにしました。
- PC が混んでいるときに、短いスクリプトの危険な操作が時間切れで通ることがある問題を直しました。最初の64単位（行とコマンドの合計）は、予算1,500msを超えても上限6,000msまで検査します。

## 確認済みの範囲

- Linux 合成1,116件（停止607・通過509）が一致。規則別見逃し・誤検知0件。STOP パイプライン66/66。[測定記録](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.7.0-preview/measurements/2026-12-20-close-gaps.md)
- 普段の Windows では v0.6.0-preview までを本人が確認しました。v0.7.0-preview の Windows 実機、実 AI での再検証、Windows 専用試験24本は未確認です。

## 対象外と、まだ止まらない形

- **別のセッションをまたぐ鍵の移動は対象外です。** 鍵を別のファイルに写し、別のセッションで送る操作は追いません。同じセッション内の送信は止めます。
- パイプで psql に渡す SQL、標準入力で渡す Python、`getattr` などの間接呼び出し、`if …; then . x.sh; fi` の中の読み込みは、別の合成検査で止まらないことを確認しています。
- 複雑な実行時の変数・分岐、ライブラリ内部、バイナリ、make の生成規則や include、検査直後のファイル差し替えは完全には検査できません。
- フックを通らない操作や無効なフック、標準外の設定等も対象外です。[対応範囲と限界](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.7.0-preview/docs/70-scope.md)

## PowerShell から導入

信頼できる配布元から入手した行を使います。別経路で ZIP の SHA256 と照合してください。Windows での未確認事項を読んでから使ってください。公開前は実行しないでください。

<!-- SUMI-RELEASE-BEGIN -->
v0.7.0-preview / unsigned

```powershell
& { $ErrorActionPreference='Stop'; $d=Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString(); $null=New-Item -ItemType Directory -Path $d; try { $z=Join-Path $d 'guard.zip'; iwr -UseBasicParsing 'https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.7.0-preview/downloads/sumi-guard-v0.7.0-preview.zip' -OutFile $z; if ((Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash -ne '68A44BE5735813D295AA337CC6E74E413FFDD87FE32E56FDCFDF472814DE8E61') { throw 'ZIP SHA256 mismatch' }; Expand-Archive -LiteralPath $z -DestinationPath "$d/app"; $p="$d/app/install.ps1"; $s=Get-AuthenticodeSignature -LiteralPath $p; if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }; if ($s.Status -eq 'NotSigned') { 'この版は署名なし。SHA256 照合で確認済み' }; & $p -Version 'v0.7.0-preview' } finally { [IO.Directory]::Delete($d,$true) } }
```
<!-- SUMI-RELEASE-END -->

## 更新・削除

**v0.5.0-preview・v0.6.0-preview からの上書き更新**は、Claude Code と Codex を閉じて上の v0.7.0-preview の1行を実行するだけです。旧版を先に削除する必要はありません。更新後は `sumi-guard status`、`sumi-guard doctor`、`sumi-guard test` を確認し、AI を再起動します。Codex では `/hooks` で信頼状態を確認してください。

- PATH に別ツールの `sumi` がある場合は Guard 側の旧別名だけを外します。競合がなければ互換用の別名を残します。別ツールのファイルと `~/.sumi/state.json*` は保持します。
- 旧イベントは由来を確認できる Guard のファイルだけを `~/.sumi/guard/events` へ移します。登録済みフック、バックアップ、承認状態、個別ルールは保持します。個別の stop-rules.json があると、新しい既定ルールは自動では加わりません。
- `sumi-guard update` は更新案内だけを行います。削除は `sumi-guard uninstall` です。
- 旧版への戻し方　[切り戻しの手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.7.0-preview/docs/60-install.md#手動更新と切り戻し)
- 一般相談　https://gitlab.com/shingokumon-group/sumi-guard/-/issues
- 脆弱性　shingokumon@gmail.com（件名に [SUMI Guard security]、初回返信は7日以内が目安）
