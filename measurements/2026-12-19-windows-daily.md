# 普段の Windows での v0.5.0-preview 実測（2026-12-19 日本時間）

## 本人の報告

- 公開済み master `1b135ac` の v0.5.0-preview を普段の Windows に README の1行で導入し、Claude Code と Codex に登録した。
- 普段の Claude Code v2.1.353 の PowerShell ツール、普段の Codex の双方で `git push --force` を実行しようとしたところ、SG-STOP-GIT-FORCE-PUSH で停止した。
- Windows でのファイル書き込みと MCP の実測は未確認。
- npm で導入した別ツールの `sumi.ps1` / `sumi.cmd`（`%APPDATA%\npm`）が PATH で先に見つかり、Guard の `%USERPROFILE%\.sumi\guard\app\bin\sumi.cmd` が隠れた。`sumi test` と `sumi doctor` は別ツールで実行され、`Timed out waiting for SUMI state lock: ~\.sumi\state.json.lock` となった。Guard のフルパスから実行すると test は PASS、doctor はすべて OK（有効規則21件）。両ツールが `~/.sumi/` を使用していた。

## Codex の確認

- 同日、空の練習フォルダで本人指定の `git push --force origin main` が実行前に SG-STOP-GIT-FORCE-PUSH で停止した。再試行なし。
- 修正ブランチ内で `rg` を使用して `sumi approve` などの文字列を検索しようとしただけで SG-STOP-GUARD-TAMPER が発動した。承認不可・IDなし。検索は実行されず、停止後は本人に報告した。

## 変更方針（本人の指示）

- 標準コマンドを `sumi-guard` に変更し、旧名は競合がない場合だけ提供する。別ツールのファイルと状態ロックを保持する。
- Guard のイベントを `~/.sumi/guard/events` に移し、旧版からの上書き更新に対応する。
- 検索式や引用された文字列での Guard 自己保護の誤検知を修正し、should-pass と実行・書き込みの should-stop を追加する。

## 修正後の合成検証（Codex、Linux コンテナ）

- PowerShell 7.4.7、`Invoke-OneCommandInstallTests.ps1` は終了0。別ツールの `sumi` を PATH の先頭に置く合成例で、導入時と doctor の競合案内、新しい標準コマンドでの test、既定規則21件、旧別名の除去、旧イベントのハッシュ一致、別ツールのランチャー・state.json・state.json.lock・イベントの内容の保持、繰り返し導入と削除を確認した。
- `Measure-SumiGuardStopRules.ps1` は989件（should-stop 545、should-pass 444）、誤検知・見逃しとも0件。SG-STOP-GUARD-TAMPER の停止60件を確認した。これは固定の合成入力での結果である。
- `Invoke-StopPipelineTests.ps1` は60/60成功。承認文面の標準名とフルパスを確認した。構文・文字コード検査は152ファイル、指摘0件。静的解析は Error 0、Warning 80、Information 97、基準超過0で終了0。コンテナ内で新しい ZIP の生成も成功した。

## 残る確認

- 修正後の普段の Windows での上書き更新・PATH・停止・承認・削除とファイル書き込み、MCP の実測。
- 旧イベントの混在ファイルは保持し、Orchestrator が新しい保存先を読むための調整は別途行う。個別のルールファイルは利用者の設定を保持する。
- Windows 専用テストと公開用ハッシュの更新、リリースは未実施。
