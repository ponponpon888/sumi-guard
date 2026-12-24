# v0.9.0-preview の候補の Windows 確認（2026-12-24 JST）

Windows PowerShell 5.1 で、停止の判定・テスト一式・承認の画面を確かめた記録。固定の入力と合成ファイルだけを使い、止めた操作そのものは実行していない。

## 環境と対象

- OS: Windows 11 Pro 10.0.26300
- PowerShell: Windows PowerShell 5.1.26100.10248
- 静的解析: PSScriptAnalyzer 1.25.0
- 対象: `feat/easy-approve-20261221`。1回目の検査全体は `59026cf8e942664e295848c92eaf69566ce83f09`、それ以外は測定の道具だけを直した `0e414a0548bec01dbafd93b9c32b4c6f286f0630`
- 直した `tools/Measure-SumiGuardStopRules.ps1` は配布物に入らない

## 結果

検査全体（`tools/Invoke-SumiGuardWindowsReleaseCheck.ps1`）は、本人が普通の PowerShell の窓で流した。

| 項目 | 1回目（`59026cf`） | 2回目（`0e414a0`） |
|---|---|---|
| STOP pipeline | PASS 75/75 | PASS 75/75 |
| Stop corpus | **FAIL** | PASS 1,345件、間違い0、時間切れ0、最長443ms |
| Approval screen | PASS | PASS |
| 全体 | **FAIL (1)** | PASS |

承認の画面では次を確かめた。導入した Guard ではなく、一時ホームに写したコマンドと合成の入力を使った。キー入力は検査の道具がその窓に送ったもの。

- 止まる → `sumi-guard approve` と `y` → 1回だけ通る → また止まる。
- Enter だけ、またはパイプで渡した `y` では承認されない。
- 番号で選べる。`--last` で一番新しい1件を承認できる。

次の3つは Claude Code から流した。

| 検査 | 結果 |
|---|---|
| 構文・文字コード | 162ファイル、指摘0 |
| 静的解析 | Error 0・Warning 79・Information 97・基準超過0 |
| テスト一式 | 38本すべて合格（1本の上限300秒） |

停止コーパスを単独で流した結果は、1,345件（停止753・通過592）で間違い0・時間切れ0。判定時間は中央値15ms・95% 58ms・最長477ms。

## Linux では動かせない24本

`docker/release-check/known-linux.txt` の24本は、上の38本に含まれる。24本とも合格した。

- Invoke-AssessmentStoreTests: PASS
- Invoke-AssessmentViewTests: PASS
- Invoke-CimProcessObserverSyntheticTests: PASS
- Invoke-ClaudeMonitorHookProfileSyntheticTests: PASS
- Invoke-CommandAssessmentHookIntegrationTests: PASS
- Invoke-DefenseInventoryTests: PASS
- Invoke-EnforcementControlSyntheticTests: PASS
- Invoke-EnforcementDemoSyntheticTests: PASS
- Invoke-EnforcementHookSyntheticTests: PASS
- Invoke-ExecutionAdapterMetadataLogLimitTests: PASS
- Invoke-GitHookSetupTests: PASS
- Invoke-HookAssessmentStoreAdapterTests: PASS
- Invoke-ManagedAssessmentStoreDemoTests: PASS
- Invoke-ManagedAssessmentVerificationConnectionTests: PASS
- Invoke-ManagedPowerShellAssessmentDemoTests: PASS
- Invoke-ManagedPowerShellAssessmentRunnerSyntheticTests: PASS
- Invoke-ManagedProcessEvidenceTests: PASS
- Invoke-MonitorHookStandardInputEncodingTests: PASS
- Invoke-MonitorHookSyntheticTests: PASS
- Invoke-OsProcessCorrelationSyntheticTests: PASS
- Invoke-OsProcessIntegrationSyntheticTests: PASS
- Invoke-OsProcessVerificationSyntheticTests: PASS
- Invoke-RealHookRunnerSyntheticTests: PASS
- Invoke-SumiGuardSelfTestTests: PASS

## 流し方

テスト一式は、公式の `Invoke-SumiGuardCiTestSuite.ps1` を1回で通したのではない。リポジトリの外に写しを作り、テストを1本ずつに分けて6本並行で流した。写しに足したのは、テスト名で絞る引数と、`PSModulePath` を 5.1 の標準の値にする1行だけ。合否の判定と1本300秒の上限は公式のまま。

## 途中の失敗

- **検査全体の1回目は Stop corpus が FAIL。** `Measure-SumiGuardStopRules.ps1` は `param` の既定値で `$PSScriptRoot` を使っていた。5.1 の `powershell.exe -File` で直接流すと、これが空になって測定の前に落ちることを確かめた。既定値の決定を本文に移し、検査全体を流し直した。合格条件は変えていない。
- **静的解析の1回目は始まらなかった。** PSScriptAnalyzer が見つからず、導入の処理に進んで `Install-PackageProvider` を読み込めずに終了した。何も導入していない。
- **テスト一式の1回目は、最初の6本のうち3本が失敗した。** `Invoke-DefenseInventoryTests`、`Invoke-ExecutionAdapterMetadataLogLimitTests`、`Invoke-MonitorHookStandardInputEncodingTests`。その回は、ログを読む道具の不具合で6本までで中断した。

静的解析とテスト3本の失敗の原因が `PSModulePath` だというのは**推測**。起動用の道具で 5.1 の標準の値を渡すようにしたら、静的解析も、新しく流し直した38本もすべて合格したことが根拠。1本ずつの原因は切り分けていない。

## 確かめていないこと

- v0.9.0-preview の Windows での導入と上書き更新。
- 実際の Claude Code・Codex での停止と承認の操作。
- 公式のテスト一式を分けずに1回で通した結果。
- `0e414a0` での Linux の一括検査。
- 検査が時間切れになると承認の照合が合わないことがある件（[12/22 の記録](2026-12-22-easy-approve.md#残ること)）。今回も直していない。

合成の結果であり、未知の書き方や実際の作業での精度は示さない。
