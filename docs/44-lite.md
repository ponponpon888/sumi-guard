# SUMI Guard Lite（見守りモードだけを1行で）

`tools/SumiGuardLite.ps1` は、SUMI Guard の**見守りモード（MONITOR フック）だけ**を扱う入口である。
記録して警告するだけで、コマンドは止めない。中身は既存の道具を呼ぶだけで、新しい書き換え処理は持たない。

| 操作 | 何をするか | 呼ぶもの |
|---|---|---|
| `Install` | 記録の保存先が無ければ作り、見守りフックを登録する。コマンドは PowerShell として判定する（版は主張しない。[docs/45](45-powershell-tool-route.md)）。古い登録があれば入れ替える | `Invoke-SumiGuardClaudeMonitorHookSetup.ps1 -Action Install`（必要なら `-InitializeStores`） |
| `Status` | 登録されているか、保存先があるかを表示する。**何も書かない** | `SumiGuard.HookSetup` の計画関数（読むだけ） |
| `Report` | 今日（日本時間）の日報を表示する | `Show-SumiGuardDailyReport.ps1` |
| `History` | 評価の記録を**読み取りだけ**で開き、1日分（日本時間。既定は今日）を新しい順に一覧する（既定20件、`-Limit` で1〜200）。`-Status` で判定を絞る。`-Id` で1件の理由と確認ポイントを出す | `Show-SumiGuardHistory.ps1`（中身は `Get-SumiGuardAssessmentRecord` と `SumiGuard.AssessmentHistory`） |
| `Uninstall` | 見守りフックの登録を外す。**記録は残す** | `Invoke-SumiGuardClaudeMonitorHookSetup.ps1 -Action Uninstall` |
| `SelfTest` | 登録されたフックに決まった入力を流し、設定を読み、版を記録する。設定は**何も書き換えない**。permissions の照合と DDL の承認は確かめない（[docs/46](46-selftest.md)） | `Invoke-SumiGuardSelfTest.ps1` |

## 使い方

```powershell
.\tools\SumiGuardLite.ps1 Install -Scope Project -ProjectPath C:\Dev\my-app
.\tools\SumiGuardLite.ps1 Status  -Scope Project -ProjectPath C:\Dev\my-app
.\tools\SumiGuardLite.ps1 Report
.\tools\SumiGuardLite.ps1 History
.\tools\SumiGuardLite.ps1 History -Date 2026-12-04 -Status DETECTED -Limit 50
.\tools\SumiGuardLite.ps1 History -Id <一覧の右端に出る32文字のID>
.\tools\SumiGuardLite.ps1 Uninstall -Scope Project -ProjectPath C:\Dev\my-app
```

- `History` の `-Date` は日本時間の日付で、その日の UTC の範囲（前日 15:00:00Z〜当日 14:59:59.9999999Z）に直して絞る。`Report` の `-Date` と同じく、既定は今日（日本時間）。
- `History` の結果の末尾の固定コード: `[LISTED]`（一覧）、`[EMPTY]`（記録が1件もない）、`[NO_MATCH]`（記録はあるが条件に合わない）、`[DETAIL_FOUND]`、`[NOT_FOUND]`（その ID が無い）。ここまでが終了コード 0。`[READ_FAILED]` などの失敗は「記録が無い」とは言わずに止まり、終了コード 1。`-Id` を付けたときは `-Date`・`-Status`・`-Limit` を使わない。
- 画面の日本語は `src/SumiGuard.AssessmentExplanation/ja-JP.json` の `history` 節にある（[assessment-explanation](assessment-explanation.md)）。

- `-Scope` は `Install` / `Status` / `Uninstall` で**必須**。既定値は持たせない（[docs/42](42-claude-monitor-hook-setup.md) と同じく、全体と1プロジェクトの取り違えを防ぐため）。
  - `User` → `%USERPROFILE%\.claude\settings.json`（全プロジェクト）
  - `Project` → `<ProjectPath>\.claude\settings.local.json`（そのプロジェクトだけ。`-ProjectPath` 省略時は今いるフォルダ）
- 記録の保存先は既定で `%LOCALAPPDATA%\SumiGuard\lite-stores`。プロジェクトの外に置き、記録を誤ってコミットしないようにする。`-StoreRoot` で変えられる。
- `-WhatIf` を付けると何も書かずに結果だけ表示する。
- 2026-11-08 の実機確認（Claude Code 2.1.319）では、導入した**その場のセッションから**記録が始まった。記録が増えないときだけ Claude Code を起動し直す。

## 止まったとき

- `[WRITE_FAILED]`: 設定ファイルの置き換えを Windows に断られた。2026-11-08 の実機では、そのフォルダで起動した Claude Code が開いたままだと `Uninstall` がこれで止まり、閉じてから再実行すると `[REMOVED]` になった。設定は変わらず、退避ファイルだけが残る。

## Lite がすること・しないこと

- `Project` 範囲で `.claude` フォルダが無いときだけ作る。`User` 範囲で `%USERPROFILE%\.claude` が無いときは作らず止まる（Claude Code が未導入か一度も起動していない合図のため）。
- 設定ファイルの書き換えは導入ツールに任せる。退避ファイルを作り、SUMI Guard の項目以外が変わらないことを確かめてから書く（docs/42）。
- 強制フックは登録しない。記録と保存先は消さない。
- 出力は人が読む日本語で、導入ツールから来た行の末尾に固定コード（例 `[INSTALLED]`）を付ける。パスは出さない。終了コードは 0=完了または変更不要、1=拒否または失敗。

## 確認済みの範囲

- `tests/Invoke-SumiGuardLiteTests.ps1`（合成の設定ファイルと、目印ファイルだけの代替保存先。CI の対象）:
  パスの決め方／`-Scope` なしの拒否／導入前の Status が何も書かない／`-WhatIf` で `.claude` も作らない／
  `.claude` が無いプロジェクトへの導入／既存設定（権限・日本語の値）を保ったまま導入し、2回目はバイト単位で不変／
  導入後の Status／壊れた設定は Status で報告し導入でも触らない／解除は項目だけを外し保存先は残す、繰り返しても変更なし／
  保存先が無いときの Report の拒否／出力にパスが無いこと。
- `tests/Invoke-SumiGuardHistoryToolTests.ps1`（`History`。一時フォルダの本物の評価ストアに合成の記録だけを入れる。CI の対象）:
  0件は `[EMPTY]`／記録ありで条件外は `[NO_MATCH]`／新しい順・`-Limit`・`-Status`／日本時間の日の境界（前日 14:59:59Z は含まず、当日 14:59:59Z は含む）／
  `-Id` の詳細（理由と確認ポイント）と無い ID の `[NOT_FOUND]`／壊れた保存先は `[READ_FAILED]` で終了コード 1（「記録が無い」と言わない）／
  対応外の記録で止まる／実行の前後で保存先のファイルのハッシュが同じ／出力にコマンドの本文とパスが無いこと。
  評価ストアは Windows の DACL を使うため、ストアを読むケースは Windows でだけ動く。pwsh 7 では評価ストアの作成が `STORE_INVALID` になり（既知の原因A）、このテストは失敗する（CI は 5.1）。
  実機での確認は [measurements/2026-12-04-lite-history.md](../measurements/2026-12-04-lite-history.md)。
- 本物の保存先の作成（DPAPI・ACL）は CI では確かめていない。Windows 以外では作成を拒否することだけ確かめている。
- 運用端末の実際の設定ファイルへの導入と、導入後に Claude Code がフックを呼ぶことは、まだ確かめていない。
