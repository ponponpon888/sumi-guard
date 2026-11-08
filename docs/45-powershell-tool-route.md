# PowerShell ツール経路の宣言（`-TrustedPowerShellToolRoute`）

## なぜ要るか

MONITOR フックは、受け取ったコマンドを**どのシェルが実行するか**をフック入力から確かめられない。
確かめられないまま判定すると推測になるので、宣言がなければすべて
`UNASSESSABLE / UNSUPPORTED_LANGUAGE`（評価不能）として記録する。

2026-11-08 の実機確認（Claude Code 2.1.319、Windows）で、Lite で導入した記録が2件とも評価不能になった。
同じ確認で、Claude Code の PowerShell ツールは **pwsh 7** で動いていた。既存の
`-TrustedWindowsPowerShellRoute` は「Windows PowerShell だ」という宣言なので、付けると事実と違う記録になる。

## 何を宣言するか

`-TrustedPowerShellToolRoute` は「この登録（matcher `PowerShell`）に来るのは Claude Code の
PowerShell ツールのコマンドで、PowerShell 系のシェル（pwsh 7 か Windows PowerShell 5.1）が実行する」
という運用者の宣言である。**版は主張しない。**

| | `-TrustedWindowsPowerShellRoute` | `-TrustedPowerShellToolRoute` |
|---|---|---|
| interpreter_kind | `WINDOWS_POWERSHELL` | `POWERSHELL_LANGUAGE` |
| interpreter_reason_code | `HOOK_REGISTRATION_RESTRICTS_HOST` | `HOOK_REGISTRATION_RESTRICTS_TOOL` |
| 保存範囲（assessment_scope） | `WINDOWS_POWERSHELL_COMMAND_V1` | `POWERSHELL_COMMAND_V1` |
| ルール | SG-CMD-001〜003 | 同じ |

- `CLAUDE_PRETOOLUSE` で tool_name が `Bash` のときは拒否する（`ROUTE_ASSERTION_REJECTED_FOR_TOOL`）。
- 2つの宣言を同時に付けると、どちらも採らない（`ROUTE_ASSERTION_CONFLICT`、評価不能）。
- フック自体は Windows PowerShell 5.1 で動き、5.1 のパーサーで読む。pwsh 7 だけの書き方
  （`&&`、三項演算子、`??` など）は読めず `PARSE_INCOMPLETE`（評価不能）のまま。推測で判定しない。

## 使い方

- Lite（`tools/SumiGuardLite.ps1 Install`）は常にこの宣言を付けて登録する。
  `Status` は登録にこの宣言があるかを表示し、古い登録（宣言なし）なら `Install` をもう一度実行すると入れ替わる。
- 導入ツールでは `-AssertPowerShellToolRoute` を付けたときだけ入る（[docs/42](42-claude-monitor-hook-setup.md)）。

## 分からないこと

- 実機の PowerShell ツールが pwsh 7 か 5.1 かは区別しない。両者で挙動が違うコマンドの差は判定に反映しない。
- matcher を手で `PowerShell` 以外に広げた場合、そのツールの入力も宣言の下で評価される。
- 日報の「確認しきれなかったもの」は理由別に表示する。宣言のない登録では
  「どのシェルで動くか確かめられないため、判定していません」と出る。

## 確認済みの範囲

- `tests/Invoke-CommandAssessmentTests.ps1`: `POWERSHELL_LANGUAGE` で検知・該当なし・未検証時の評価不能。
- `tests/Invoke-ClaudeMonitorHookProfileSyntheticTests.ps1`（Windows の CI）: 宣言ありで検知され `POWERSHELL_COMMAND_V1`
  で保存される／Bash での拒否／2つの宣言の衝突。
- `tests/Invoke-SumiGuardLiteTests.ps1`: Lite の登録に宣言が入り Windows PowerShell と書かない／古い登録の報告と入れ替え。
- 実機（2026-11-08、Claude Code 2.1.319、Windows）: Lite の古い登録が `Install` で `UPDATED` になり `[TOOL_ROUTE_ASSERTED]` に変わった。そのあと Claude Code の PowerShell ツールで実行した `Set-ItemProperty`（HKCU の Run への登録、`-WhatIf` 付き）が検知あり（SG-CMD-003）として保存され、日報に出た。害のないコマンドは「該当なし」。宣言前の登録の4件は理由付きの評価不能のまま残っている。
