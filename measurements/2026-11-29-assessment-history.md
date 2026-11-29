# 評価履歴の一覧・絞り込み・詳細：合成試験記録

## 対象と環境

- 日時：2026-11-29 17:59 JST。
- 実施者：ChatGPT。別担当が専用試験と独立レビューを行い、主担当が最終版の試験・静的解析を再確認。
- 対象：`SumiGuard.AssessmentHistory` の一覧・詳細、専用試験、既存CI試験一覧への1行追加。
- 基点：`3cd56e617322e67fada1843d70ac8bcbe093849e`。[日本語説明のDraft MR !7](https://gitlab.com/shingokumon-group/sumi-guard/-/merge_requests/7) のhead。
- 基点の親はAssessmentViewのDraft MR !6、`8fd796bfe57fe886cfd5645b917031bf53797324`。
- 環境：Linux上のPowerShell 7.6.6、PSScriptAnalyzer 1.25.0。既にSHA-256を確認した作業用ポータブル配布物を使用。
- 取得範囲：関連30ファイルの限定スナップショット。GitLabの基点コミットに対し、全30ファイルのSHA-256一致を作業前に確認した。
- 新規5ファイル、既存3ファイルへの追加。既存の表示・説明・ストア・評価・許可モジュールは変更していない。編集対象外27ファイルのSHA-256は基点と一致。
- 合成の評価記録と読み取り結果だけを使用。実ストア・実ログ・資格情報・本文・Windows設定・恒久フックは使っていない。依存資源の欠落試験は一時フォルダのコピーだけを変更し、終了時に清掃する。

## 最終結果

すべてLinux / PowerShell 7.6.6での結果。Windows PowerShell 5.1の実行結果ではない。

- `tests/Invoke-AssessmentHistoryTests.ps1`：**33/33成功、終了コード0**。
- `tests/Invoke-AssessmentExplanationTests.ps1`：**29/29成功、終了コード0**。
- `tests/Invoke-AssessmentViewTests.ps1`：**34/34成功、終了コード0**。
- 3組の合成試験は計 **96/96成功**。最後の修正は履歴モジュールの変数名と履歴試験の名称であり、その後に履歴33件を再実行した。依存先のコード・試験は回帰確認後も変更していない。
- 新規PowerShell3ファイルのPSScriptAnalyzer：**解析エラー0、指摘0、終了コード0**。
- 新規3ファイルと既存CIランナーを `PSUseCompatibleSyntax` / `TargetVersions=5.1` で確認：**解析エラー0、指摘0**。対照入力 `$x = $null ?? 1` では指摘1件を検出した。
- リポジトリ所定の `Invoke-SumiGuardSyntaxCheck.ps1`：限定スナップショットのPowerShell **17ファイル、指摘0、終了コード0**。
- 新規PowerShell3ファイルはASCIIのみ、UTF-8 BOMなし、LF。既存CIランナーのBOMと、追加1行以外のバイト列は保持した。

### 履歴専用試験で確認したこと

- 0件の正常入力と、その詳細のNOT_FOUND。正常な入力に対する条件不一致はNO_MATCH。
- 状態4種類、評価元4種類、日本語の状態名、許可未評価・承認と実行未観測・真正性未確認。
- UTCの実時刻による新しい順。同一時刻のZ / +00:00、小数桁の違い、9/a/fを含むIDのordinal昇順。入力の順序を逆転しても同じ出力。
- 現在のカルチャーを変えた場合の順序と期間検索。
- 期間の両端包含、1 tickだけ範囲外の時刻、片側だけの期間、複数条件の積集合。
- 全件・一致件・表示件の区別、既定50件、上限200件、残件のhas_more。上限は絞り込みと順序決定の後に適用。
- 件数0を伴う読み取り失敗、短い失敗返値、失敗入力内の不正レコードや任意のエラー文を正常な空履歴へ変換しないこと。
- ID限定の読み取り結果の拒否。入力の項目・型・件数・配列次元・本文非収録フラグの検査。
- 不正な検索条件・日付・時差・逆転範囲・IDを固定の失敗として返すこと。
- 絞り込み条件外や表示上限の後ろの重複ID、未対応schema、不正レコードを拒否。詳細取得でも目的の記録より後ろを検査。
- 日本語の検出理由と確認ポイント、検出とPARTIAL_UNASSESSABLEの共存。上限から省略されたIDの詳細取得。
- 入力不変、入力の後からの変更や返値間の変更が伝わらない深いコピー。
- wrapperとレコードのScriptProperty、および文字列・配列の追加getterを実行しないこと。
- 全ストリームを捕捉し、固定の合成カナリーや余分な出力を返さないこと。
- 日本語と空配列のJSON往復、公開関数2つ、依存モジュール欠落・非空履歴での日本語資源欠落。

### 独立レビュー

別担当がモジュール、manifest、試験、契約文書、README、CHANGELOG、CIへの追加を確認。コードの修正を要する指摘なし。

Linux / PowerShell 7.6.6で独立した2つのプローブも実行し、終了コード0。

- 年0001と9999、時刻表記の違い、tr-TRカルチャー、同一時刻の期間、表示上限、別IDの未対応schemaを組み合わせた順序・件数・詳細・失敗状態。
- 同名のグローバル説明関数を置いても、その関数を呼ばず、明示的に読み込んだ依存先の公開コマンドを使用すること。

レビュー後、文書を「各レコードの説明生成時」の日本語資源エラーへ限定した。0件の入力では説明生成を呼ばないため、EMPTYは日本語資源を含む全依存先の健康診断を表さない。対応する試験名にもnonemptyを付けた。

### 途中で修正した静的解析の指摘

- 試験の補助関数名 `Assert-TestIds` に複数形の警告1件。`Assert-TestIdOrder` へ変更。
- モジュールの `$matches` に自動変数への代入の警告1件。`$matchingEntries` へ変更。
- どちらも規則の抑制や除外を加えず、最終版を再解析して0件を確認した。

## 実行方法

Linuxで使用したPowerShell実行ファイルから、各試験を個別に `-NoProfile -NonInteractive -File` で実行した。

```powershell
pwsh -NoProfile -NonInteractive -File tests/Invoke-AssessmentHistoryTests.ps1
pwsh -NoProfile -NonInteractive -File tests/Invoke-AssessmentExplanationTests.ps1
pwsh -NoProfile -NonInteractive -File tests/Invoke-AssessmentViewTests.ps1
pwsh -NoProfile -NonInteractive -File .github/scripts/Invoke-SumiGuardSyntaxCheck.ps1
```

静的解析はPSScriptAnalyzer 1.25.0を明示的にImport-Moduleし、新規モジュール・manifest・試験の3ファイルに `Invoke-ScriptAnalyzer -Path` を実行。解析エラーも別途集計した。

互換構文確認は次の設定を、新規3ファイルと変更したCIランナーの4ファイルに適用した。

```powershell
@{
    Rules = @{
        PSUseCompatibleSyntax = @{
            Enable = $true
            TargetVersions = @('5.1')
        }
    }
}
```

## 試験対象の内容ハッシュ

試験・静的解析の最終版と、今回の契約・案内・試験登録を固定するSHA-256。この測定文書自身は自己参照になるため対象に含めない。公開先headはDraft MRに記載し、公開後のファイル内容照合の結果もMR・共有記録で報告する。

- `src/SumiGuard.AssessmentHistory/SumiGuard.AssessmentHistory.psm1`
  - SHA-256: `bcd54a1bb21580ac00d3d45be4c3881c0cd32176c5c35384dfc04841ffa98379`
- `src/SumiGuard.AssessmentHistory/SumiGuard.AssessmentHistory.psd1`
  - SHA-256: `9e07384149028fffbf71850d11791e7374580c5fee042e1b1bfb57127c18e063`
- `tests/Invoke-AssessmentHistoryTests.ps1`
  - SHA-256: `530435f1e78f66608397ac4efbde698a7f1be1fe8700156192c42ec6de56646d`
- `docs/assessment-history.md`
  - SHA-256: `0a31f4e6529dc4610d8feb2fc501d70e623e47ffd6a6a1a278a6d429e8b4f59c`
- `.github/scripts/Invoke-SumiGuardCiTestSuite.ps1`
  - SHA-256: `60fbadb4046567496c82ddcd013e09792e9963d8d1690c2de75d436b23826b3c`
- `README.md`
  - SHA-256: `95936709f65401452e3b670df53a00157a0f0a995d63f397adec046cdf2aecc4`
- `CHANGELOG.md`
  - SHA-256: `f35d9cf2b05a5079cda4cac6709647757984591fd26ff85d335d84d509b6e5a1`

## 未検証・対象外

- **Windows PowerShell 5.1での実行は未検証**。静的な互換構文の確認はWindows実行の代わりにならない。
- 限定スナップショットの試験であり、全リポジトリの試験、既存CIランナー全体、GitLab/GitHubのCI実行を示すものではない。既存CIランナーへ登録したことと、CIが実行されたことは別である。
- 実ストアからの読み取り結果との接続、ロックやACL、DPAPI、実フック、運用環境の性能・容量・同時更新・更新通知は未検証。
- 件数と時刻順は、渡された結果内の記録に関するもの。運用記録の完全性・最新性・真正性や、操作の安全性・許可・承認・実行を証明しない。
- スマホで触れる画面、Orchestra連携、通知、人の承認、行動実行、フィジカルAIとの接続は今回の実装に含まない。
- 前提のDraft MR !6・!7を含め、Windows側の確認と取り込み判断は別途必要。既存masterへのマージ、デプロイ、恒久設定の変更は行わない。
