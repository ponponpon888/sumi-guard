# SUMI Guard Lite（見守りモードだけを1行で）

`tools/SumiGuardLite.ps1` は、SUMI Guard の**見守りモード（MONITOR フック）だけ**を扱う入口である。
記録して警告するだけで、コマンドは止めない。中身は既存の道具を呼ぶだけで、新しい書き換え処理は持たない。

| 操作 | 何をするか | 呼ぶもの |
|---|---|---|
| `Install` | 記録の保存先が無ければ作り、見守りフックを登録する。コマンドは PowerShell として判定する（版は主張しない。[docs/45](45-powershell-tool-route.md)）。古い登録があれば入れ替える | `Invoke-SumiGuardClaudeMonitorHookSetup.ps1 -Action Install`（必要なら `-InitializeStores`） |
| `Status` | 登録されているか、保存先があるかを表示する。**何も書かない** | `SumiGuard.HookSetup` の計画関数（読むだけ） |
| `Report` | 今日（日本時間）の日報を表示する | `Show-SumiGuardDailyReport.ps1` |
| `Uninstall` | 見守りフックの登録を外す。**記録は残す** | `Invoke-SumiGuardClaudeMonitorHookSetup.ps1 -Action Uninstall` |
| `SelfTest` | 登録されたフックに決まった入力を流し、設定を読み、版を記録する。設定は**何も書き換えない**。permissions の照合と DDL の承認は確かめない（[docs/46](46-selftest.md)） | `Invoke-SumiGuardSelfTest.ps1` |

## 使い方

```powershell
.\tools\SumiGuardLite.ps1 Install -Scope Project -ProjectPath C:\Dev\my-app
.\tools\SumiGuardLite.ps1 Status  -Scope Project -ProjectPath C:\Dev\my-app
.\tools\SumiGuardLite.ps1 Report
.\tools\SumiGuardLite.ps1 Uninstall -Scope Project -ProjectPath C:\Dev\my-app
```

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
- 本物の保存先の作成（DPAPI・ACL）は CI では確かめていない。Windows 以外では作成を拒否することだけ確かめている。
- 運用端末の実際の設定ファイルへの導入と、導入後に Claude Code がフックを呼ぶことは、まだ確かめていない。
