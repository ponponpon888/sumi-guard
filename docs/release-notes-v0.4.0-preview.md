# SUMI Guard v0.4.0-preview（プレリリース）

CAFE LAB 向けの先行版です。**コード署名はありません。** ZIP の SHA256 で配布物を確認します。

- 対象コミットと公開日　タグ v0.4.0-preview が指すコミット、2026-12-19
- 主な変更　Claude Code と Codex の危険な操作を実行前に止める STOP フック、1回だけ使える承認、日本語の停止理由、1行での導入と削除、sumi doctor（[変更履歴](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.4.0-preview/CHANGELOG.md)）
- 配布物　[sumi-guard-v0.4.0-preview.zip](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.4.0-preview/downloads/sumi-guard-v0.4.0-preview.zip) · [SHA256SUMS.txt](https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.4.0-preview/downloads/SHA256SUMS.txt)

## 確認済み

- シェル・ファイル書き込み・MCP の3入口での停止（Linux コンテナ）　[Claude Code v2.1.353](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.4.0-preview/measurements/2026-12-19-claude-code-stop-docker.md) · [Codex CLI 0.179.0](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.4.0-preview/measurements/2026-12-18-s2-codex-stop-docker.md)
- Linux での一括検証（docker/release-check）Total PASS。既知の Linux 失敗24本は合否から除外

## 未確認

- Windows 上での導入から削除まで、Windows 上の Claude Code・Codex での停止
- Windows 専用テスト24本。以前 Windows で固まった ClaudeMonitorHookProfile テストを含む

## 既知の制限

フックを通らない操作は止められません。文書やテストデータに危険な操作の例が含まれると、誤って止めることがあります。[対応範囲と限界](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.4.0-preview/docs/70-scope.md)

## PowerShell から導入

信頼できる配布元から入手した行を使います。別経路で ZIP の SHA256 と照合してください。上の「未確認」を読んでから使ってください。

<!-- SUMI-RELEASE-BEGIN -->
v0.4.0-preview / unsigned

```powershell
& { $ErrorActionPreference='Stop'; $d=Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString(); $null=New-Item -ItemType Directory -Path $d; try { $z=Join-Path $d 'guard.zip'; iwr -UseBasicParsing 'https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.4.0-preview/downloads/sumi-guard-v0.4.0-preview.zip' -OutFile $z; if ((Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash -ne '07F4E14CE3A46FB24BAAC369412B92FF8765C0B3EF3580841AA9839BDCCD05A5') { throw 'ZIP SHA256 mismatch' }; Expand-Archive -LiteralPath $z -DestinationPath "$d/app"; $p="$d/app/install.ps1"; $s=Get-AuthenticodeSignature -LiteralPath $p; if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }; if ($s.Status -eq 'NotSigned') { 'この版は署名なし。SHA256 照合で確認済み' }; & $p -Version 'v0.4.0-preview' } finally { [IO.Directory]::Delete($d,$true) } }
```
<!-- SUMI-RELEASE-END -->

## 更新・削除

版は sumi status で確認できます。sumi update は更新の案内だけを行います。削除は sumi uninstall です。診断情報は自動送信しません。

- 旧版への戻し方　v0.3.0-preview は導入方式が異なります。[切り戻しの手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.4.0-preview/docs/60-install.md#手動更新と切り戻し)
- 一般相談　https://gitlab.com/shingokumon-group/sumi-guard/-/issues
- 脆弱性　shingokumon@gmail.com（件名に [SUMI Guard security]、初回返信は7日以内が目安）
