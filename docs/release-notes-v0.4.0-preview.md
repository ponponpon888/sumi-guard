# SUMI Guard リリースノート

- 対象コミットと公開日　<完全な SHA と日付>
- 動作確認　<Windows、PowerShell、AI の版と測定記録>
- 主な変更と既知の制限　<利用者向けの要約>
- 配布物　<固定版 ZIP と SHA256SUMS.txt へのリンク>
- 署名付きの場合　<発行者、拇印、タイムスタンプ>

## PowerShell から導入

信頼できる配布元から入手した行を使います。別経路で ZIP の SHA256 と照合してください。公開前は実行しないでください。

<!-- SUMI-RELEASE-BEGIN -->
v0.4.0-preview / unsigned

```powershell
& { $ErrorActionPreference='Stop'; $d=Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString(); $null=New-Item -ItemType Directory -Path $d; try { $z=Join-Path $d 'guard.zip'; iwr -UseBasicParsing 'https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.4.0-preview/downloads/sumi-guard-v0.4.0-preview.zip' -OutFile $z; if ((Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash -ne '07F4E14CE3A46FB24BAAC369412B92FF8765C0B3EF3580841AA9839BDCCD05A5') { throw 'ZIP SHA256 mismatch' }; Expand-Archive -LiteralPath $z -DestinationPath "$d/app"; $p="$d/app/install.ps1"; $s=Get-AuthenticodeSignature -LiteralPath $p; if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }; if ($s.Status -eq 'NotSigned') { 'この版は署名なし。SHA256 照合で確認済み' }; & $p -Version 'v0.4.0-preview' } finally { [IO.Directory]::Delete($d,$true) } }
```
<!-- SUMI-RELEASE-END -->

## 更新・削除

版は sumi status で確認できます。sumi update は更新の案内だけを行います。削除は sumi uninstall です。診断情報は自動送信しません。

- 旧版への戻し方　<設定互換性と復元先>
- 一般相談　https://gitlab.com/shingokumon-group/sumi-guard/-/issues
- 脆弱性　shingokumon@gmail.com（件名に [SUMI Guard security]、初回返信は7日以内が目安）
