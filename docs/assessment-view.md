# 評価結果を表示用データに整理する

`SumiGuard.AssessmentView` は、保存済み評価レコードと同じ形のオブジェクトを受け取り、本文を含まない表示用のデータを返す独立モジュールです。現行の評価結果を保ちながら、許可・人の承認・実行の証拠と区別します。

この段階では、スマホの画面や通知、実行の許可を行う機能には接続していません。共有する設計の正本は [SUMIシリーズの共通イベント案](https://gitlab.com/shingokumon-group/shared-ideas/-/blob/main/notes/sumi-series/2026-11-24-guard-event-format.md) と [現行コードとの照合](https://gitlab.com/shingokumon-group/shared-ideas/-/blob/main/notes/sumi-series/2026-11-29-guard-event-format-code-review.md) です。本書はGuard内の実装契約です。

## 呼び出し

manifest は `src/SumiGuard.AssessmentView/SumiGuard.AssessmentView.psd1`。公開関数は次の1つだけです。

```powershell
ConvertTo-SumiGuardAssessmentView -AssessmentRecord $record
```

`$record` は呼び出し元が取得した、1件の評価レコードです。ストアの結果全体、生のJSON文字列、実行前イベント、記録の成否を示すALLOW/DENYオブジェクトは受け付けません。入力を省略した場合も、対話入力を求めず固定の失敗結果を返します。

モジュールはストアを読み書きせず、本文を復号せず、フック・コマンド・外部APIを呼びません。入力が本物のGuardに由来するか、すでに保存されているかも確認しません。

## 入力の範囲

現行AssessmentStoreの `ExecutionSafetyAssessment`、`schema_version=1`、`ruleset_version=sumi-guard-command-rules/1.0.0` に限定します。別の版や将来のルールを扱う場合は、意味と表示を確認してから対応を追加します。

入力は、次の13項目だけを持つ、通常の `PSCustomObject` です。項目名と固定コードの大文字・小文字を区別します。

- `schema_version`：整数の1。PowerShellによるJSON整数型の差に対応するため、Int32とInt64を受け付けます。文字列・小数・真偽値からの変換はしません。
- `record_type`：`ExecutionSafetyAssessment`。
- `assessment_id`：小文字の16進数32桁。
- `execution_id`：`SYNTHETIC_TEST` はnull、それ以外の対応する出所では小文字の16進数32桁。
- `occurred_at_utc`：ISO形式のUTC文字列。末尾は `Z` または `+00:00`。秒の小数部は省略、または1〜7桁。文字列の表記を保ち、日本時間への変換は表示側で行います。
- `assessment_status` と `assessment_reason_code`：下記の既存評価の組み合わせ。
- `assessment_scope`：`WINDOWS_POWERSHELL_COMMAND_V1` または `POWERSHELL_COMMAND_V1`。
- `evaluation_origin`：`SYNTHETIC_TEST`、`MANAGED_EXECUTION`、`CODEX_PRETOOLUSE_HOOK`、`CLAUDE_PRETOOLUSE_HOOK` のいずれか。
- `ruleset_version`：上記の固定版。
- `findings`：配列。0件でも空配列が必要です。各要素は `rule_id`、`rule_version`、`severity`、`reason_code` の4項目だけです。
- `content_included` と `source_excerpt_included`：どちらも真偽値のfalse。

評価結果の整合条件は次のとおりです。

- `DETECTED`：1件以上の指摘。全体の理由はnullまたは `PARTIAL_UNASSESSABLE`。
- `NO_DETECTION`：指摘0件、全体の理由はnull。「対応ルールに一致しなかった」という意味を保ちます。
- `UNASSESSABLE`：指摘0件。理由は `CONTENT_UNAVAILABLE`、`UNSUPPORTED_LANGUAGE`、`PARSE_INCOMPLETE`、`DYNAMIC_COMMAND_TARGET`、`ENCODED_PAYLOAD_NOT_INSPECTED`、`NOT_EVALUATED_AT_CAPTURE` のいずれか。
- `EVALUATION_FAILED`：指摘0件、理由は `RULE_ENGINE_ERROR`。

指摘は、現行の `SG-CMD-001`、`SG-CMD-002`、`SG-CMD-003` と、それぞれに対応する版・重大度・固定理由の組み合わせだけを受け付けます。同じルールの重複、余分な項目、nullや単一オブジェクトを配列の代わりに渡すことは拒否します。

### JSONを読むとき

この関数はJSONの解析を担当しません。呼び出し元は、時刻を文字列として保持してください。検証に使ったPowerShell 7.6.6では、`ConvertFrom-Json` の既定動作がISO日時をDateTimeに変換するため、`-DateKind String` を指定して確認しています。テストは `DateKind` パラメーターがある環境だけこの指定を使います。

DateTimeオブジェクトを渡した場合、コンバーターは推測で文字列へ戻さず拒否します。生JSONの重複キー等が解析時に失われた場合、その元の情報をこの関数で復元・検査することはできません。

## 出力の意味

返値は常に `success`、`status`、`view` の3項目です。`success=true` は表示用データへの変換が完了した意味だけです。

変換できた場合は `status=CONVERTED`。`view` には次の情報を入れます。

- `schema_version=1`、`record_type=AssessmentView`、`source_record_type=ExecutionSafetyAssessment`。
- 元の `assessment_id`、`execution_id`、`occurred_at_utc`。
- 元の評価状態・理由、評価範囲・出所、ルール版、指摘一覧。
- `policy_status=NOT_EVALUATED`：操作の許可は判定していません。
- `approval_status=NOT_OBSERVED`：人の承認を観測していません。
- `execution_status=NOT_OBSERVED`：操作の実行結果を観測していません。「操作が未実行」と断定する値ではありません。
- `source_authenticity=NOT_VERIFIED`：形式を検証しただけで、出所の真正性は確かめていません。
- `display_only=true`、`content_included=false`、`source_excerpt_included=false`。

`NO_DETECTION` をallowへ、`DETECTED` をdenyへ変換しません。現行 `Get-SumiGuardRecordingDecision` のALLOWは監視継続・記録成功等の判断なので、この関数への入力としても扱いません。

`execution_id` は元の値を保持し、形式と出所との整合だけを確認します。参照先レコードの存在や、同じ操作の証拠であることは確認しません。ID・日時の形式が正しくても、記録の出所を証明するものではありません。

### 変換できなかった場合

`success=false`、`view=null` と、次の固定コードだけを返します。入力値・例外本文・パス等を理由の文字列へ埋め込みません。

- `INVALID_RECORD`：項目・型・形式・状態の組み合わせが不正。
- `UNSUPPORTED_SCHEMA`：未対応の整数の形式版。
- `UNSUPPORTED_RECORD`：評価レコード以外の種類。
- `UNSUPPORTED_RULESET`：未対応のルールセット。
- `UNSUPPORTED_VALUE`：未対応の評価状態・範囲・出所・ルールID。
- `CONVERSION_FAILED`：予期しない変換処理の失敗。

## 本文と入力の扱い

本文・自由な要約・メールアドレス等の追加項目を受け付けません。固定コードと形式を検証した必要最小限のメタデータから、別のオブジェクトを作ります。指摘配列とその要素も作り直し、画面側が返値を変更しても元の入力へ影響させません。

レコードと指摘のプロパティは通常のデータ項目に限定し、ScriptPropertyのgetterを実行しません。文字列や配列に付いた拡張情報も検査時に実行せず、出力の文字列へ持ち越しません。これはPowerShellプロセス自体を隔離する機能ではありません。

この機能は入力全体から秘密を発見するスキャナーではありません。形式に合うID等に任意の情報を符号化することまで検出するものではなく、信頼できる呼び出し経路と組み合わせる必要があります。

## 検証

専用テストは `tests/Invoke-AssessmentViewTests.ps1`。架空のオブジェクトだけを使い、状態の区別、許可への昇格防止、不正形式、出力への余分な内容の混入、入力の不変性を確認します。既存CIランナーの対象一覧にも追加しています。

実施した環境・結果・対象ファイルのハッシュは [測定記録](../measurements/2026-11-29-assessment-view.md) にあります。Linux上のPowerShellでの合格から、Windows PowerShell 5.1、DPAPI・ACL、実フック、スマホの表示や通知の動作確認済みとは扱いません。
