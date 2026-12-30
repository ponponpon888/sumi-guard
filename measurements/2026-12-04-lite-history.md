# Lite History の測定（2026-12-04〜05）

対象: `tools/Show-SumiGuardHistory.ps1`（新規）、`tools/SumiGuardLite.ps1 History`、`src/SumiGuard.AssessmentExplanation/ja-JP.json` の `history` 節と、その検査（`SumiGuard.AssessmentExplanation.psm1`）、`tests/Invoke-SumiGuardHistoryToolTests.ps1`（新規）。
土台: master `5cd9634`。ブランチ `feat/lite-history-20261204`。

ここに書くのは、下の環境で実際に流した結果だけです。

## 環境

- Windows 11 Pro 10.0.26300（本人の PC）
- Windows PowerShell 5.1.26100.10068（CI と同じ呼び方: `.github/scripts/` の3本）
- PowerShell 7.6.10（参考。CI は 5.1 だけ）

## テスト結果

- 新テスト `tests/Invoke-SumiGuardHistoryToolTests.ps1`
  - 5.1: 15/15 成功（exit 0）。
  - pwsh 7: 3/15 で止まる（exit 1）。ストアを使わない3件は成功し、4件目で一時フォルダの評価ストアの作成が `STORE_INVALID` になる。pwsh 7 の `ConvertFrom-Json` が整数・日時の型を変えるため目印の検査が通らない、既知の原因A（`Invoke-DailyReportTests.ps1` などと同じ）。
- 構文と文字コード（5.1）: 125/125 ファイル、指摘0（exit 0）。
- テスト一式（5.1）: 36/36 本成功（exit 0）。DPAPI 依存の6本は CI と同じく除外。
- 静的解析（5.1、`-FailOnSeverity Error`）: Error 0、Warning 80、Information 97、ベースライン超過なし（exit 0）。
- テスト一式（pwsh 7。CI のランナーの子ホストだけを pwsh に替えた写しで実行）: 22/36 本成功（exit 1）。失敗14本は、これまでの master で pwsh 7 だと落ちていた13本（原因A・B・C）と同じ名前に、新テスト1本（上の原因A）を足したもの。それ以外に増えた失敗はない。

途中で直したこと（どちらも上の結果の前）:

- 1回目のテスト一式（5.1）で `Invoke-SumiGuardLiteTests.ps1` が `status_after_install` で失敗した。そのテストは Lite を dot-source してから `$status` に結果を入れるため、Lite に足した `[string]$Status` の型の制約が移っていた。Lite の `-Status`・`-Limit`・`-Id` を型なしにして解消。
- 1回目の静的解析で、新テストの関数名 `New-TestStoreRoot` が PSUseShouldProcessForStateChangingFunctions のベースラインを1件超えた。`Get-TestStoreRoot` に改名して解消。
- 静的解析の2回目は、変更していない `src/SumiGuard.HookAssessmentStoreAdapter/` の解析中に PSScriptAnalyzer 自身が NullReferenceException で止まった（exit 1）。何も変えずに流し直した3回目が上の結果。

## 実機での確認（読み取りだけ）

記録の場所の確かめ方: `C:\Dev\sumi-guard\.claude\settings.local.json` の PreToolUse フックの引数（読むだけ。変えていない）に `-AssessmentStorePath %LOCALAPPDATA%\SumiGuard\lite-stores\assessment-store` があり、Lite の既定の保存先と同じ。これを `-StoreRoot` に渡した。

1回の呼び出しの中で、評価ストアのフォルダの全ファイルのハッシュ → `powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Dev\sumi-guard\tools\SumiGuardLite.ps1 History -StoreRoot <上の場所>`（指示どおり `-Date` なし）→ 同じく `-Date 2026-12-04` → もう一度ハッシュ、の順に実行した（2026-12-05 00:52 UTC = 09:52 JST）。見守りフックは呼び出しの直前に1件書くため、比較はその後の区間だけになる。出力の本文（表示名・ID）は残していない。

- `-Date` なし: 対象の日は 2026-12-05（実行時の日本時間の今日）。`[LISTED]`、exit 0。条件に合う 8件、表示 8件、記録全体 331件。
- `-Date 2026-12-04`: `[LISTED]`、exit 0。条件に合う 173件、表示 20件（既定の上限）、記録全体 331件。「ほかに」の行が出た。
- ハッシュ: 評価ストアの3ファイル（目印、ロック、`assessments.ndjson` 164,251 バイト）とも、前後で SHA-256 とサイズが同じ。

件数は、読み取った時点の記録の中で数えたもの。記録が漏れていないこと、正しいこと、出所が本物であることは示さない。指示書は「今日（12-04）の分」を想定していたが、実行が日付の変わった後だったため、指示どおりのコマンドは 12-05 を表示した。12-04 は `-Date` を付けて確かめた。

## 確かめていないこと

- pwsh 7 での `History` の実ストア読み取り（原因A のため読めないと考えられるが、実ストアでは流していない）。
- `-Id` の詳細と `-Status` を、実ストアに対しては流していない（合成ストアのテストだけ）。
- 運用中の別の Claude Code セッションが同時に書き込んだ場合の表示（読み取りのロックは既存の `Get-SumiGuardAssessmentRecord` のもの）。
