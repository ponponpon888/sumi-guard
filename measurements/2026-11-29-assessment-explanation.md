# 日本語の評価説明：合成試験と静的確認

確認日：2026-11-29（日本時間）

執筆AI・確認AI：ChatGPT Work Mode。テスト作成と独立したコード・文言レビューは並列担当を含む。以下の最終機能試験と静的確認は実装担当が実行した。

## 対象と基点

- 基点：GitLab `shingokumon-group/sumi-guard` のAssessmentView、[Draft MR !6](https://gitlab.com/shingokumon-group/sumi-guard/-/merge_requests/6)、コミット `8fd796bfe57fe886cfd5645b917031bf53797324`。
- 新規：`SumiGuard.AssessmentExplanation`、固定の `ja-JP.json`、専用テストと実装説明。
- 既存CIランナーは専用テストの登録1行のみ追加。READMEとCHANGELOGに説明を追加した。
- 基点の評価処理・AssessmentView・ストアは変更していない。今回意図して更新した3ファイルを除き、取得した基点の21ファイルはSHA-256が同一。
- GitLabから検証済みの24ファイルをコピーした限定スナップショットで確認した。完全なリポジトリのcloneや全試験ではない。ローカルのスナップショット用git履歴はリモートへpushせず、GitLab上の基点SHAから意図したファイルだけを保存する。

## 環境

- Linux x64 / Debian 13、PowerShell 7.6.6（Core）。
- PSScriptAnalyzer 1.25.0。
- 作業用に展開済みのPowerShellと解析器を使用。システム・CurrentUserへの導入は行っていない。取得元とハッシュ確認は[基点の測定記録](2026-11-29-assessment-view.md)にある。
- ユーザーのWindows PCでは実行していない。

## 機能試験

実行方法はPowerShell 7.6.6の `-NoLogo -NoProfile -NonInteractive -File`。最終対象の結果：

- `tests/Invoke-AssessmentExplanationTests.ps1`：**29件中29件成功、失敗0、終了コード0**。約1.65秒。
- `tests/Invoke-AssessmentViewTests.ps1`：**34件中34件成功、失敗0、終了コード0**。約1.44秒。

専用テストは次を確認した。

- 4状態の日本語ラベル、3検出ルールの説明と確認ポイント。
- 6種類の評価不能理由、検出と評価不能が共存する `PARTIAL_UNASSESSABLE`、評価処理失敗の理由。
- 許可・人の承認・実行・真正性を未評価／未観測／未確認として保つこと。
- 元のメタデータ・null・指摘順序の保持、入力を変更しないこと。
- 入力と出力、別々の返値、次回の固定文言の間で可変オブジェクトを共有しないこと。
- 不正入力を固定コードとnullで拒否すること。全PowerShell出力ストリームに架空の本文の目印が出ないこと。
- ScriptPropertyと文字列・配列の拡張getterを呼ばないこと。
- 日本語のJSON往復、公開関数が1つだけであること。
- 日本語資源の欠落・JSON破損・未対応の資源schema・必須項目欠落・空文言と、依存モジュール欠落を固定失敗として扱うこと。

資源や依存の欠落を確認する場合だけ、OSの一時ディレクトリに作った専用コピーを変更し、finallyで削除した。共有の原本、実ストア、実ログ、実資格情報、Windows設定、恒久フック、外部APIには接続していない。

## 静的確認

- 新規モジュール・manifest・専用テストの3ファイルにPSScriptAnalyzer 1.25.0を実行：**解析エラー0、指摘0、終了コード0**。ルール除外・基準値緩和なし。
- 新規3ファイルと変更したCIランナーに `PSUseCompatibleSyntax`、`TargetVersions=5.1` を適用：**解析エラー0、指摘0、終了コード0**。5.1非対応のnull合体演算子を含む固定文字列の対照試験は指摘1件。
- 既存 `.github/scripts/Invoke-SumiGuardSyntaxCheck.ps1` を限定スナップショットに対して実行：**PowerShellの14ファイル、構文・文字コードの指摘0、終了コード0**。
- 新規PowerShellの3ファイルはASCIIのみ・UTF-8 BOMなし・LF。日本語JSONはUTF-8 BOMなしで、明示的なUTF-8デコードを使う。変更した既存CIランナーのBOMは保持した。
- 意図した9ファイルだけをstageし、`git diff --cached --check` は終了コード0。未stageの差分はない。
- 上記の構文互換確認は、Windows PowerShell 5.1で実行した結果ではない。

初回のモジュール解析では、状態を変更する動詞とみなされる内部ヘルパー名への指摘が1件と、解析器のNullReferenceが1件出た。返値を組み立てるだけの関数を `Get-SumiGuardExplanationResult` へ改名し、最終3ファイルの解析を再実行してエラー・指摘ともに0件を確認した。内部エラーの原因は特定していない。解析器のエラーを無視して合格扱いにしていない。

## 独立レビュー

既存の評価ロジックと説明文を照合した。

- タスク登録は自動起動だけに限らないため、SG-CMD-003は「タスク登録・自動起動設定の変更」とした。
- SG-CMD-002の説明は保護機能に加え、監査とログ記録の無効化も含めた。
- `CONTENT_UNAVAILABLE` は取得失敗に限定せず、「評価に必要な内容を利用できませんでした」とした。
- `DYNAMIC_COMMAND_TARGET` は実行先・設定値を特定できない場合に加え、現在の解析方法が対応しない処理も説明した。
- 検出した形と実際に起きた変更を区別し、確認ポイントから実行許可へ飛躍しないことを確認した。

上記2つの理由文言の指摘は反映後に再読され、解消を確認した。コード上のブロッカーと追加修正の推奨事項はなかった。独立レビュー担当は機能試験を追加実行していない。

## 最終試験対象のSHA-256

- `src/SumiGuard.AssessmentExplanation/SumiGuard.AssessmentExplanation.psm1`：`ccc82baa4e850099483823f32f4f8450aacf8d36156baa469939dab8f376e2f0`
- `src/SumiGuard.AssessmentExplanation/SumiGuard.AssessmentExplanation.psd1`：`6ab8051a719b0af79f9f02b749c2f631e8b291e37a95b35146b90e3a41ceb081`
- `src/SumiGuard.AssessmentExplanation/ja-JP.json`：`0e532675034bb528dc8613d55a816529633c9ac740e8ee62d3abb64e84d324cf`
- `tests/Invoke-AssessmentExplanationTests.ps1`：`ebb9408d543d032f7f45e6f679ffee1dafc4948e0ed87a6eac0b4ab846debec3`
- `.github/scripts/Invoke-SumiGuardCiTestSuite.ps1`：`ba38c8cd613c6d596695d8a914c0dc8fa37f1bf405be77b09ada417361ec972a`

## 未実施・残る確認

- Windows PowerShell 5.1での実行、WindowsのDPAPI・ACL・実フック・実ストアは未検証。
- 既存CIランナー全体とリポジトリの全試験は未実施。GitLab CIの構成・起動はしていない。
- スマホ画面・履歴一覧・絞り込み・通知・Orchestraへの接続は未実装・未検証。
- 固定文言の選択は、評価の正しさや入力の真正性、操作の安全・実行許可・承認・実行結果を証明しない。
- 今回の変更はMR !6への依存を明示した後続のDraft MRとして扱う。基点MRと合わせ、Windows PowerShell 5.1で専用試験と所定の構文・静的解析を確認し、結果を追記して取り込み可否を判断する。
