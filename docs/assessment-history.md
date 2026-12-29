# 評価履歴の一覧・絞り込み・詳細

`SumiGuard.AssessmentHistory` は、呼び出し元が取得済みの評価レコードを検査し、新しい順の一覧と、1件の日本語の詳細を返すモジュールです。評価状態・評価元・UTC期間を組み合わせて絞り込めます。

基点は [日本語説明のDraft MR !7](https://gitlab.com/shingokumon-group/sumi-guard/-/merge_requests/7)、コミット `3cd56e617322e67fada1843d70ac8bcbe093849e`。`AssessmentExplanation` と、その依存先の `AssessmentView` を使います。今回の成果は画面に渡すデータ処理であり、Orchestraやスマートフォンの画面との接続は別の作業です。

## 入力となる読み取り結果

一覧と詳細は、同じ `ReadResult` を受け付けます。既存の `Get-SumiGuardAssessmentRecord` を **AssessmentIdなし** で呼び出した、全件読み取り結果の形式です。このモジュール自身は、その読み取り関数を呼びません。

正常な入力は、次の5項目だけを持つ通常の `PSCustomObject` です。

- `success`：Booleanの `true`。
- `status`：文字列 `RECORDS_READ`。
- `record_count`：0以上のintまたはlongで、配列の実際の長さと一致する値。
- `records`：1次元配列。0件でも空配列が必要です。
- `content_included`：Booleanの `false`。

各レコードは、[AssessmentView](assessment-view.md) が対応する `ExecutionSafetyAssessment` v1の形式です。文字列のUTC時刻、状態と理由の組み合わせ、評価元、ルール、本文非収録の条件を、既存の検査に通します。JSONから復元する場合も、日時をDateTimeへ自動変換せず、UTCの文字列を保つ必要があります。

`success=false` の読み取り結果は `READ_FAILED` にします。失敗時の `record_count=0` や `records=[]` を、記録のない正常なストアとは扱いません。既存APIの引数不正時の短い返値にも対応します。失敗入力でも `success` と文字列の `status` は必要で、許される項目は上記5種類に限ります。入力元のエラー文や任意のstatus文字列を出力へ転記しません。

プロパティは `PSNoteProperty` に限定します。未知の項目やScriptPropertyなどのgetterを含むオブジェクトは `INVALID_READ_RESULT` です。正常入力の必須項目欠落・型違い・件数不一致も同じ失敗になります。

既存APIのID指定読み取りが返す `RECORD_FOUND` と `RECORD_NOT_FOUND` は `SOURCE_SCOPE_UNSUPPORTED` です。1件だけを探した結果を、履歴全体や全体の空状態と取り違えないためです。詳細の検索も、この全件結果に対してモジュール内で行います。

`total_count` は **渡された読み取り結果内で検査できた件数** です。ストア全体の完全性、取りこぼしのなさ、最新性、出所の真正性を証明しません。入力の形式が正しくても、その記録が実ストア由来だと確認する機能ではありません。

## 一覧を取得する

manifestは `src/SumiGuard.AssessmentHistory/SumiGuard.AssessmentHistory.psd1` です。公開関数は一覧用と詳細用の2つです。

```powershell
Get-SumiGuardAssessmentHistory -ReadResult $readResult

Get-SumiGuardAssessmentHistory -ReadResult $readResult `
    -AssessmentStatus 'DETECTED' `
    -EvaluationOrigin 'SYNTHETIC_TEST' `
    -FromUtc '2026-11-28T15:00:00Z' `
    -ToUtc '2026-11-29T14:59:59.9999999Z' `
    -Limit 20
```

絞り込み項目は、指定した条件のすべてに一致するレコードを選びます。

- `AssessmentStatus`：`DETECTED`、`NO_DETECTION`、`UNASSESSABLE`、`EVALUATION_FAILED` のいずれか1つ。
- `EvaluationOrigin`：`SYNTHETIC_TEST`、`MANAGED_EXECUTION`、`CODEX_PRETOOLUSE_HOOK`、`CLAUDE_PRETOOLUSE_HOOK` のいずれか1つ。
- `FromUtc`、`ToUtc`：下限と上限。どちらも境界を含みます。`Z` または `+00:00` のUTC表現で、秒の小数部分は省略または1〜7桁です。
- `Limit`：intまたはlongの1〜200。既定値は50件です。文字列の `"50"` やBooleanからの暗黙変換はしません。

状態・評価元・期間は省略またはnullで無指定です。空文字、大文字小文字の違うコード、未知の値、不正な日付、UTC以外の時差、下限が上限を超える範囲、範囲外のLimitは `INVALID_FILTER` になります。入力値を丸めたり、条件を黙って外したりしません。期間の両端が同じ時刻なら、その時刻の記録に絞ります。日付だけの入力や画面側の現地時刻からUTCへの変換は扱いません。

順序は **UTCの実際の時刻が新しい順、同じ時刻ならassessment_idのordinal昇順** です。時刻文字列をそのまま並べ替えないため、`Z` と `+00:00`、小数桁の長さが違っても、同じ時刻は同じ基準で並びます。元のUTC文字列は出力に保ちます。

Limitは絞り込みと並べ替えの後に適用します。今回の版にはページ番号・offset・cursorはありません。残る件数は `has_more` と各件数で示し、無指定の上限を超える場合は期間や状態を絞るか、Limitを200まで広げられます。

### 一覧の返値

返値は `success`、`status`、`history` の3項目です。

- `LISTED`：条件に合う記録がある。`success=true`。
- `EMPTY`：正常な入力のレコードが0件。`success=true`。
- `NO_MATCH`：正常な入力には記録があるが、条件に合わない。`success=true`。
- 失敗状態：`success=false`、`history=null`。

成功時の `history` は次の内容です。

- `schema_version=1`、`record_type=AssessmentHistory`。
- `total_count`：入力全件、`matched_count`：条件に一致した全件、`returned_count`：今回返す件数。
- `limit` と `has_more`。`matched_count > returned_count` のときだけ `has_more=true`。
- `sort=OCCURRED_AT_UTC_DESC_ASSESSMENT_ID_ASC`。
- `filters`：`assessment_status`、`evaluation_origin`、`from_utc`、`to_utc`。指定していない項目はnull。
- `items`：表示順の配列。0件でも空配列。
- `display_only=true`、`content_included=false`、`source_excerpt_included=false`。

`items` の1件は、検査済みの `assessment_view`、日本語の `status_label`、nullまたは日本語の `reason_label`、日本語の `finding_titles` 配列です。ルールの題名の順序は元の評価を保ちます。`PARTIAL_UNASSESSABLE` の理由も、検出項目と同時に残します。

`assessment_view` は[既存の契約](assessment-view.md)を保ちます。許可は `NOT_EVALUATED`、人の承認と実行結果は `NOT_OBSERVED`、真正性は `NOT_VERIFIED` です。評価元や実行IDが存在しても、実行済みの表示には置き換えません。

## 1件の詳細を取得する

```powershell
Get-SumiGuardAssessmentHistoryDetail -ReadResult $readResult `
    -AssessmentId '11111111111111111111111111111111'
```

IDは小文字の16進数32文字に限定します。省略、null、空文字、別の型、不正な形式は、対話入力を求めず `INVALID_ASSESSMENT_ID` になります。

返値は `success`、`status`、`detail` の3項目です。

- `DETAIL_FOUND`：`success=true`。`detail` に[AssessmentExplanation](assessment-explanation.md)の完全な説明オブジェクトを返します。状態の説明、全体の理由、各検出項目、確認ポイント、許可・承認・実行・真正性の境界を含みます。
- `NOT_FOUND`：`success=true`、`detail=null`。検査済みの入力に、そのIDがない状態です。入力が0件の場合も同じです。
- 失敗状態：`success=false`、`detail=null`。読み取り失敗を「該当なし」へ置き換えません。

詳細は、一覧のLimitや絞り込みには依存しません。同じ読み取り結果に含まれていれば、一覧から省略された記録もIDで探せます。呼び出しの間にストアを再読込みしないため、一覧と詳細に同じ結果を渡せば同じ時点の入力を使えます。新しく読み直した場合の更新・削除検知は別の機能です。

## 不正な記録を隠さない

一覧と詳細のどちらも、検索対象を選ぶ前に **入力内の全レコード** を検査します。条件外・表示上限より後ろ・別IDの記録に不正や未対応があっても、成功した部分だけを返しません。

- 不正・未対応の記録は、既存の `INVALID_RECORD`、`UNSUPPORTED_SCHEMA`、`UNSUPPORTED_RECORD`、`UNSUPPORTED_RULESET`、`UNSUPPORTED_VALUE`、`CONVERSION_FAILED` を引き継ぎます。
- 同じ `assessment_id` が2件以上あれば `DUPLICATE_ASSESSMENT_ID` です。内容が同じ場合も、恣意的にどちらかを選びません。
- 説明用の関数を読み込めなければ `DEPENDENCY_UNAVAILABLE`。各レコードの説明生成時に、日本語の資源の問題や説明の失敗があれば、既存の `TEXT_CATALOG_UNAVAILABLE`、`EXPLANATION_FAILED` などを引き継ぎます。0件の入力では説明生成を呼ばないため、空状態を返したことは、日本語資源を含む全依存先の健康診断にはなりません。
- 想定外の一覧・検索処理の失敗は `QUERY_FAILED` です。

失敗時は一覧や詳細をnullにし、途中の件数や成功した記録を正常な履歴のように返しません。問題のあったレコードの本文・ID・パス・例外文も付けません。複数の問題がある入力では、全問題の列挙ではなく、最初に検出した固定の失敗状態を返します。公開関数の検索引数が不正な場合は、その検査が読み取り結果の検査に先行します。

## 副作用とコピー

モジュールの読み込みでは固定の隣接モジュールを読み、そこから固定の日本語JSONが読み込まれます。実際に読み込んだモジュールの公開コマンドを保持して呼び出し、同名のグローバル関数へ解決し直しません。

検索時は渡されたデータだけを処理し、入力を変更しません。返値の配列・表示オブジェクト・説明は毎回新しく作ります。画面側が返値を書き換えても、元の記録、別の返値、次の呼び出しで使う固定文言へ影響しません。

ストア・ロック・本文・実ログ・資格情報・ネットワーク・AI API・Windows設定・恒久フックは開きません。保存やストアの新規作成・修復を行わず、操作の許可、承認、実行、通知も行いません。`NO_DETECTION` は対応ルール内での検出なしとして扱います。

## 検証と残る接続

専用試験は `tests/Invoke-AssessmentHistoryTests.ps1`。架空の読み取り結果だけを渡し、並び順、絞り込み、上限、空状態と失敗の区別、詳細、全件検査、コピーの独立性などを確認します。AssessmentViewとAssessmentExplanationも回帰確認します。

測定環境、実際の結果、対象ハッシュは[測定記録](../measurements/2026-11-29-assessment-history.md)に記載します。Windows PowerShell 5.1での実行、既存ストアとの接続、全リポジトリの試験、Orchestraのスマホ画面は今回の検証に含みません。合成試験で一覧を作れることを、運用履歴をスマホで閲覧できる状態とは扱いません。
