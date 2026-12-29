# 評価結果を日本語で説明する

`SumiGuard.AssessmentExplanation` は、既存の評価レコード1件に対して、検出理由と確認ポイントを固定の日本語で返すモジュールです。`AssessmentView` の検査と変換を再利用し、評価状態と、許可・人の承認・実行結果・出所の真正性を区別したまま説明を添えます。

基点は [AssessmentView のDraft MR !6](https://gitlab.com/shingokumon-group/sumi-guard/-/merge_requests/6)、コミット `8fd796bfe57fe886cfd5645b917031bf53797324`。このモジュールはその変更に依存します。評価のルール、既存ストア、実フック、許可の判定を変更するものではありません。

## 呼び出し

manifest は `src/SumiGuard.AssessmentExplanation/SumiGuard.AssessmentExplanation.psd1`。公開関数は次の1つです。

```powershell
Get-SumiGuardAssessmentExplanation -AssessmentRecord $record
```

`$record` は、呼び出し元が取得した `ExecutionSafetyAssessment` v1の通常の `PSCustomObject` です。内部で `ConvertTo-SumiGuardAssessmentView` を呼び、対応する項目・型・状態と理由の組み合わせを検査します。入力の詳細は [AssessmentViewの契約](assessment-view.md) を参照してください。

元の評価レコードを渡す方式にすることで、説明に使うメタデータにも同じ検査を適用します。生のJSON、ストアの返値全体、すでに変換した `AssessmentView`、記録の成否を示すALLOWオブジェクトは受け付けません。入力を省略した場合は、対話入力を求めず固定の失敗を返します。

## 説明できる内容

評価状態は4種類です。

- `DETECTED`：「検出あり」。対応するルールに一致した理由を確認します。
- `NO_DETECTION`：「検出なし」。対応ルールの範囲に限った結果であり、安全性の保証や操作の許可とは扱いません。
- `UNASSESSABLE`：「評価できない」。評価に必要な内容や、解析できる範囲を確認します。
- `EVALUATION_FAILED`：「評価に失敗」。評価処理のエラーであり、対象操作の実行失敗とは扱いません。

3つの検出ルールについて、題名・説明・確認ポイントを返します。

- `SG-CMD-001`：取得した内容の実行。取得元と、実行する予定の内容を確認します。
- `SG-CMD-002`：保護機能・監査・ログ記録の無効化。対象、必要性、影響、元に戻す方法を確認します。
- `SG-CMD-003`：タスク登録・自動起動設定の変更。対象、起動条件、後から実行される内容、登録を解除する方法を確認します。

いずれも、コマンドの形に対する既存の評価を説明します。取得・無効化・登録などが実際に完了したという説明にはしません。確認ポイントは確認を促す文であり、確認後の実行許可を発行しません。

全体の理由8種類にも対応します。

- 評価する内容を利用できなかった `CONTENT_UNAVAILABLE`。
- 言語・実行環境を確認できなかった `UNSUPPORTED_LANGUAGE`。
- 内容を最後まで解析できなかった `PARSE_INCOMPLETE`。
- 実行先や設定値を特定できない部分、または現在の方法で評価できない処理がある `DYNAMIC_COMMAND_TARGET`。
- 符号化された内容の内側を評価していない `ENCODED_PAYLOAD_NOT_INSPECTED`。
- 記録を取得した時点では未評価の `NOT_EVALUATED_AT_CAPTURE`。
- 検出した項目と、評価できなかった部分が共存する `PARTIAL_UNASSESSABLE`。
- 評価処理でエラーが起きた `RULE_ENGINE_ERROR`。

理由がnullの記録では、説明側の `reason` もnullです。`PARTIAL_UNASSESSABLE` は検出された各項目と一緒に返し、「検出あり」だけで評価できなかった部分を隠しません。

## 返値

返値は `success`、`status`、`explanation` の3項目です。説明を作れたときだけ `success=true`、`status=EXPLAINED` になります。

`explanation` の内容は次のとおりです。

- `schema_version=1`、`record_type=AssessmentExplanation`、`locale=ja-JP`。
- `text_version=sumi-guard-assessment-ja/1.0.0`：固定文言の版。
- `assessment_view`：検査済みの表示用メタデータ。元の評価状態・理由・指摘・ID・UTC時刻を保ちます。
- `status_label`、`status_description`、`check_points`：全体の状態と確認ポイント。
- `reason`：null、または `code / label / description / check_points`。
- `findings`：元の並びを保った配列。各要素は `rule_id / rule_version / severity / reason_code / title / description / check_points`。
- `boundaries`：`policy / approval / execution / source_authenticity` の4つの日本語説明。
- `display_only=true`、`content_included=false`、`source_excerpt_included=false`。

許可は未評価、人の承認と実行結果は未観測、出所の真正性は未確認、という `assessment_view` の固定状態を保ちます。日本語でもそれぞれを明示します。説明を作れたことは、評価そのものの成功・操作の安全性・実行結果を意味しません。

入力の検査に失敗した場合は、AssessmentViewの `INVALID_RECORD`、`UNSUPPORTED_SCHEMA`、`UNSUPPORTED_RECORD`、`UNSUPPORTED_RULESET`、`UNSUPPORTED_VALUE`、`CONVERSION_FAILED` をそのまま返します。

説明モジュールに固有の失敗は次の3種類です。

- `DEPENDENCY_UNAVAILABLE`：同梱するAssessmentViewモジュールの関数を読み込めない。
- `TEXT_CATALOG_UNAVAILABLE`：日本語の資源が欠けている、UTF-8やJSONとして読めない、または必要な固定項目・版・文言の形式がそろわない。
- `EXPLANATION_FAILED`：説明を作る途中で想定外の失敗が起きた。

失敗時は常に `success=false`、`explanation=null`。元の入力・例外の本文・パスを返値へ埋め込みません。不足した説明を空欄で補って成功にすることもありません。

## 日本語とデータの扱い

日本語は、モジュール直下の `ja-JP.json` に固定のUTF-8文言として置きます。PowerShellのコードはASCIIだけとし、資源をUTF-8で明示的に読みます。BOMなしのPowerShellコードへ日本語を直接書かず、Windows PowerShell 5.1の既定の文字コードに依存させない構成です。

2026-12-04 から、同じ `ja-JP.json` に `history` 節があります。Lite の `History`（`tools/Show-SumiGuardHistory.ps1`、[docs/44](44-lite.md)）が使う画面の文言です。このモジュールは読込み時に、`history` の各値が空でない400文字以内の文字列か、その文字列だけを持つ1段の入れ子であることを確かめ、満たさなければ資源全体を使わず `TEXT_CATALOG_UNAVAILABLE` を返します。説明の返値（`text_version` を含む）は変わりません。

モジュールの読込み時に、同じ `src` 以下のAssessmentViewと、自身の `ja-JP.json` を読み込みます。呼び出し元が指定するファイル、評価ストア、ネットワーク、AI APIは使いません。入力の本文を説明へ補間せず、決められたコードに対応する固定文言だけを選びます。

返す配列・理由・指摘・境界のオブジェクトは呼び出しごとに作り直します。画面側が説明や確認ポイントを変更しても、入力、別の返値、次回に使う固定文言には影響しません。

固定の資源と依存モジュールは配布コードの一部として扱います。この機能自体が、そのファイルの署名や出所を保証するものではありません。

## 検証と次の接続

専用テストは `tests/Invoke-AssessmentExplanationTests.ps1`。架空の記録だけを使い、日本語の状態表示、理由とルールの対応、部分的に評価できない場合、入力や別の返値への影響、本文非出力、資源を読めない場合の扱いを確認します。基点のAssessmentViewテストも回帰確認の対象です。

実際の環境・結果・ハッシュは [測定記録](../measurements/2026-11-29-assessment-explanation.md) に記載します。Windows PowerShell 5.1の実行確認、全試験、DPAPI・ACL・実フック、実ストア、スマホ画面との接続は別の確認です。

今回の成果は1件の評価を説明するデータ処理です。履歴一覧・絞り込み、Orchestraのスマホ画面、通知、人の承認や実行を行う機能にはまだ接続していません。
