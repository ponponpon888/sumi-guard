# SUMI Guard リリースノート

- 対象コミットと公開日　<完全な SHA と日付>
- 動作確認　<Windows、PowerShell、AI の版と測定記録>
- 主な変更と既知の制限　<利用者向けの要約>
- 配布物　<固定版 ZIP と SHA256SUMS.txt へのリンク>
- 署名付きの場合　<発行者、拇印、タイムスタンプ>

## PowerShell から導入

信頼できる配布元から入手した行を使います。別経路で ZIP の SHA256 と照合してください。公開前は実行しないでください。

<!-- SUMI-RELEASE-BEGIN -->
ビルド時に版、署名の有無、固定ハッシュ入りの1行を挿入します。
<!-- SUMI-RELEASE-END -->

## 更新・削除

版は sumi-guard status で確認できます。sumi-guard update は更新の案内だけを行います。削除は sumi-guard uninstall です。診断情報は自動送信しません。

- 旧版への戻し方　<設定互換性と復元先>
- 一般相談　https://gitlab.com/shingokumon-group/sumi-guard/-/issues
- 脆弱性　shingokumon@gmail.com（件名に [SUMI Guard security]、初回返信は7日以内が目安）
