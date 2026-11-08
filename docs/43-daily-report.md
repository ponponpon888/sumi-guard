# 日報（評価記録の1日分を、読める文章にする）

`tools/Show-SumiGuardDailyReport.ps1` は、AssessmentStore に保存された評価記録のうち
指定した1日分を、エンジニアでなくても読める日本語の日報にして表示する読み取り専用の道具である。
文章を組み立てる部分は `SumiGuard.DailyReport` の `ConvertTo-SumiGuardDailyReport` に分けてあり、
ファイルの読み書きをしない。

## 使い方

```powershell
# 今日（日本時間）の日報を表示する
.\tools\Show-SumiGuardDailyReport.ps1 -StorePath $assessmentStore

# 日付を指定して、Markdown ファイルにも書き出す
.\tools\Show-SumiGuardDailyReport.ps1 -StorePath $assessmentStore `
  -Date '2026-11-08' `
  -OutputPath .\sumi-guard-report-20261108.md
```

- `-Date` は `yyyy-MM-dd`。省略すると、`-UtcOffsetMinutes`（既定 540 = 日本時間）で見た今日。
- `-OutputPath` は BOM なし UTF-8 で**新しいファイルにだけ**書く。既にあれば `[OUTPUT_EXISTS]` で止まり、上書きしない。
- 失敗時は `Daily report: failed [<状態コード>]` だけを出し、終了コードは 1。例外の本文やパスは出さない。

## 日報に載るもの

- その日に確認したAIのコマンドの件数と、内訳（注意が必要／確認しきれなかった／確認した範囲では該当なし）
- 記録元ごとの件数（Claude Code / Codex / SUMI Guard経由の実行）
- 注意が必要だったものの時刻・記録元・ルールの説明・重大度（50件まで。超えた分は件数だけ）
- 毎回同じ「この日報で分からないこと」

## 数え方の決まり

- 1日の区切りは指定した時差での 0:00 から翌 0:00 まで（終わりは含まない）。
- 試験データ（`SYNTHETIC_TEST`）は合計に入れず、件数だけ別に書く。
- 知らない判定コードは「確認しきれなかったもの」に数え、問題なしにも検知にも寄せない。
- 時刻が読めない記録、時差の付いていない時刻、必要な項目が欠けた記録は「形式が読めず数に入れなかった記録」に数える。
- 知らない記録元・ルールは、コードを付けて「不明」と表示する。

## 日報で分からないこと

- 評価は**実行する前**の記録である。実際に実行されたか、強制モードで止められたかは、この日報からは分からない。
- 評価の範囲は PowerShell のコマンド（Windows PowerShell と宣言したもの、または版を主張しない PowerShell ツール経路。docs/45）と初期ルール（SG-CMD-001〜003）だけ。「該当なし」は安全の保証ではない。
- 評価記録はコマンドの本文を持たないので、日報にも本文は載らない。

## 確認済みの範囲

- `tests/Invoke-DailyReportTests.ps1` が合成データで、日付の検証、日の境界、件数、並び順、不明・壊れた記録の扱い、
  件数の上限、時差、本文が漏れないことを確かめる（どの OS でも動く）。
- 実際の AssessmentStore に保存して CLI を通す結合試験は Windows だけで走り、それ以外では `not_run` として報告する。
- 2026-11-08 に実機（Claude Code 2.1.319、Windows、Lite で導入）で、`Set-ItemProperty` による自動起動の登録（`-WhatIf` 付き）が「注意が必要だったもの」に出ることを確認した。
