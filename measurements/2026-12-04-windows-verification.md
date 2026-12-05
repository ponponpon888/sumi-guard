# Windows PowerShell 5.1 での初回実行（2026-12-04）

対象: 2026-11-29 に作られ、それまで PowerShell で一度も実行されていなかった MR !6・!7・!8 と、手元 PC にだけあった鍵スキャン（!11）。それぞれの MR のコメントに書いた結果をまとめたもの。

ここに書くのは、下の環境で実際に流した結果だけです。

## 環境

- 本人の PC（kuron）、Claude Code 2.1.336 から実行
- Windows PowerShell 5.1.26100.10068（CI と同じ呼び方: `.github/scripts/` の3本）
- PowerShell 7.6.10（参考）
- PSScriptAnalyzer 1.25.0
- 各 MR の head を detach した使い捨ての worktree で実行。未コミットの変更は混ぜていない。

## 結果

| 対象 | 構文（5.1） | テスト一式（5.1） | 静的解析（5.1） | テスト一式（7） |
|---|---|---|---|---|
| master `7511fae`（比較用） | 106/106 | 30/30 | Error 0 / Warning 80 / Info 97 | 17/30 |
| !6 `8fd796b` | 109/109 | 31/31 | 同上、ベースライン超過なし | 18/31 |
| !7 `3cd56e6` | 112/112 | 32/32 | 同上 | 19/32 |
| !8 `5bea25c`（直す前） | 115/115 | **32/33** | 同上 | 20/33 |
| !8 `a4fe55f`（直した後） | 115/115 | 33/33 | 同上 | — |
| !11 `0a5a217` | 114/114 | 32/32 | 同上 | 19/32 |
| !11 に master を取り込んだ `8bed78e`（= マージ後の master と同じ中身） | 123/123 | **35/35** | 同上 | 22/35 |

新しく足したテストは、5.1・7 とも全件成功: AssessmentView 34/34、AssessmentExplanation 29/29、AssessmentHistory 33/33、SecretScanner 22/22、GitHookSetup 20/20。

## !8 の 5.1 での失敗

`extended_array_and_string_getters_are_not_used_or_returned` が 5.1 だけで落ちた。原因はテストの準備部分（`tests/Invoke-AssessmentHistoryTests.ps1`）で、5.1 では配列の `Count` を上書きできないこと。準備部分だけ飛ばした写しでは 33/33 で、モジュール本体は 5.1 でも正しく動いていた。5.1 では `Count` の上書きを飛ばし、`Length` で同じ経路を確かめる形に直した（`a4fe55f`）。

## pwsh 7 の失敗

どの対象でも、master と同じ13本が落ちる（ストアの作成が `STORE_INVALID` になる原因A ほか、元からのもの）。MR で増えた失敗はない。手元の MONITOR フックは `C:\Dev\sumi-guard\.claude\settings.local.json` に `powershell.exe`（5.1）で登録されていることを読み取りで確認したので、運用中の記録はこの失敗の影響を受けない。

## 確かめていないこと

- GitLab のパイプライン（まだ無い）。
- pre-commit フックを実際の作業リポジトリに入れたときの動き。
