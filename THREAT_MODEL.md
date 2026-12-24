# SUMI Guard Threat Model

## 文書の位置付け

これは、公開 `master` の確認済みコミット `a10fade0f2243aafab0a455744124d15a0705f3f`（2026-10-31時点、v0.2.0-preview 以降）を対象にした読み取りベースの脅威整理です。実装済みの制御、既存テスト、残余リスクを分けて記載します。未マージPRや設計書の提案を、実装済みの制御として数えません。

### 公開済み・未マージ・設計の区別

- **公開済み**: `master` に含まれる `hooks/`、`src/`、`tools/`、既存 `tests/`、`.github/workflows/`。
- **取り込み済み**: PR #8、#9、#10。PR #5、#6、#7の変更はPR #8経由で取り込み済みです。PR #15〜#25（強制モードのゲート1〜4、opt-in 強制フック、デモ）と PR #26〜#29（管理下プロセス証拠の強化）も取り込み済みです。PR #2の署名・受領証・監査整合性は含みません。PR #30（記録の改ざん検知）と PR #31（MONITORフックの登録・解除）の2行は、`master` の `3734bac`（2026-11-06）の実装を読んで追加しました。PowerShell ツール経路の宣言の1行は、この変更（2026-11-08）で追加しました。これらの行以外は上記 `a10fade` 時点の整理のままです。
- **公開masterの制御**: MONITORフックの既定MetadataOnly、AssessmentStoreの不正ACL拒否（自動修復なし）、master限定push CI、ReadOnly公開API2件、3種NDJSONログの各16MiB上限を含みます。直接アダプタ呼出しは従来の本文保存契約を維持します。加えて、opt-in の強制フック（`hooks/Invoke-SumiGuardEnforcementHook.ps1`）、運用者だけが置ける設定と緊急停止（`SumiGuard.EnforcementControl`）、記録の成否からの判定と Claude Code への固定 deny 応答を含みます。強制フックはどの恒久設定にも登録していません。証拠の帰属とマージ記録は [docs/27-core-privacy-review-summary.md](docs/27-core-privacy-review-summary.md) を参照してください。
- **設計のみ**: `docs/19`、`docs/23`、`docs/24` に記載された将来の相関、インタープリター検証等。`docs/26` の ENFORCE_RECORDING は Claude Code の1経路だけ実装・実測済みで、Codex 経路と恒久登録は未実施です。設計書の存在は実装・運用検証を意味しません。

## 保護対象

1. **資格情報**: コマンド本文、引数、トークン、秘密鍵、Cookie、環境由来の機密値。
2. **開発の可用性**: 監査機能の失敗が、意図せず開発操作を停止・遮断しないこと。反対に、記録失敗を成功と誤表示しないこと。
3. **証拠の意味**: 実行前入力、評価、実行済み状態、OS観測、相関の確度を混同しないこと。
4. **ログ機密性**: 保存記録、失敗通知、標準出力・標準エラー、CIログに本文や例外詳細を不要に残さないこと。

## 信頼境界

| 境界 | 前提と扱い |
|---|---|
| 外部コンテンツ | コマンド本文、ファイル内容、ネットワーク由来文字列は攻撃者が制御し得る入力として扱う。本文を安全な証拠とはみなさない。 |
| AIホスト | `PreToolUse`入力を渡す主体。フック入力は実行前の情報であり、対象プロセスの実行や実行結果を証明しない。deny の尊重は Claude Code 2.1.309 の Write ツール（ゲート2）と 2.1.310 の Bash ツール（ゲート4）で実測したが、他の版・他のツール・Codex では保証しない。 |
| 管理下ランナー | 明示的に管理された実行経路でのみ、起動ファイル・引数・本文の一致を別途確認できる。通常フックの入力にその証明があるとは扱わない。 |
| Windowsユーザー | DPAPI `CurrentUser` とACLは通常の別ユーザーアクセスを抑えるが、同じユーザー権限の別プロセス、管理者、侵害済みセッションを信頼境界の外へ押し出せない。 |
| 外部監査基準 | 署名、失効、受領証、監査整合性などの要求は、masterの保存記録だけでは満たしたと判断しない。 |
| GitHub CI | 公開リポジトリ上の構文、解析、合成試験を確認する場所。運用端末のDPAPI、ACL、恒久フック、実資格情報を再現しない。 |

## 脅威と対応

| 脅威 | 公開masterの制御 | 既存テスト・検証資料 | 残余リスク／未確認事項 |
|---|---|---|---|
| コマンド本文や資格情報が評価・通知・CIログへ漏れる | CommandAssessmentは本文を評価するが、評価レコードは`content_included=false`、フック通知は固定コード・例外本文なし。保存本文はLocalStoreのDPAPI保護経路へ渡る。 | `tests/Invoke-CommandAssessmentTests.ps1`、`tests/Invoke-MonitorHookSyntheticTests.ps1`、`docs/19`、`docs/20` | MONITORは既定MetadataOnlyで、本文保存は明示指定時だけ。評価中の本文はメモリに存在し、直接アダプタ呼出しは既定で本文を保存する。本文漏えいを完全には防がない。 |
| 保存先のACL・reparse pointが弱く、記録を読取・改変・差替えされる | LocalStore、ExecutionAdapter、AssessmentStoreがACL、継承、reparse point、markerを検査する。既存ストアを無条件に修復する制御ではない。 | `tests/Invoke-LocalStoreTests.ps1`、`tests/Invoke-ExecutionAdapterIntegrationTests.ps1`、`docs/20`、`docs/21` | DPAPI依存3試験は候補 `87e6fb2` で通常PowerShellから23/23 PASS（CIでは除外）。管理者、同一ユーザー、侵害済みセッション、特殊ACLプロバイダー、ネットワーク共有は未検証。 |
| 記録失敗を成功・安全・実行済みと誤表示する | `collection_status`、`content_status`、保存状態、`automatic_deny`を分離。MONITORは評価・保存失敗を固定通知と状態へ反映し、実行済みへ格上げしない。 | `tests/Invoke-MonitorHookSyntheticTests.ps1`、`tests/Invoke-AssessmentStoreTests.ps1`、`docs/19`、`docs/23` | 通知経路自体も失敗し得る。既定のMONITORでは記録に失敗しても実行は続く。記録失敗時にdenyするENFORCE_RECORDINGは opt-in の別フックで、入力が読めない場合と内部エラーでは通す（fail-open）。 |
| 実行前イベントを実行済みの証拠として利用する | `CODEX_PRETOOLUSE_HOOK`、`MANAGED_EXECUTION`、`SYNTHETIC_TEST`を区別し、`ExecutionIntentRecorded`を実行結果と別扱いにする。 | `tests/Invoke-AssessmentStoreTests.ps1`、`tests/Invoke-ManagedAssessmentVerificationTests.ps1`、`docs/24` | フックイベントに対象PIDや実行結果がない。OS観測との相関は`INFERRED_MATCH`までで、`DIRECT_MATCH`や実行成功を保証しない。 |
| `NO_DETECTION`を安全保証として誤解する | README、評価器、評価テストで、対応ルールに一致しない状態と安全を分離する。対応ルールは限定された3ルール。 | `tests/Invoke-CommandAssessmentTests.ps1`、`README.md`、`docs/23` | 未知の言語、動的生成、難読化、未対応の危険操作、入力欠落は検知できないか評価不能になる。 |
| 外部コンテンツやAIホストが不正な入力を渡す | フックはイベント名、ツール名、識別子、`tool_input.command`の存在と型を検証し、無効入力を評価・保存・denyへ補完しない。 | `tests/Invoke-MonitorHookSyntheticTests.ps1`、`tests/Invoke-CommandAssessmentHookIntegrationTests.ps1` | ホスト自体の真正性、呼出し順、設定、対象シェルはフックJSONだけでは証明できない。`TrustedWindowsPowerShellRoute`は管理された呼出し条件でのみ意味を持つ。 |
| OS観測が短命プロセスや後続入力を取り逃す | OS観測とアプリ側イベントを別記録し、相関不能を`UNMATCHED`等で残す。 | `kit/sumi-guard-prototype/`、`tests/Invoke-ManagedPowerShellAssessmentRunnerSyntheticTests.ps1`、`docs/19` | ポーリングは短命プロセスを取り逃し得る。`write_stdin`による後続本文は現行フックで取得できない。常駐監視は未実装。 |
| ReadOnly表示が記録を変更する | ReadOnly派生モジュールは読取り用2関数だけを公開し、既存ロックを共有読取で開く。空ストアでロックを新規作成せず、本文を返さない。 | `tests/Invoke-ReadOnlyCliTests.ps1`、`docs/22`、`measurements/2026-10-05-readonly-lock-validation.md` | リポジトリ配置後の運用確認、全Windowsファイルシステム差異、管理者による変更耐性は未検証。 |
| メタデータログが無制限に増え、保存先の容量を圧迫する | 公開masterは3種NDJSONを各16MiBで判定し、超過を追記前に拒否して記録失敗として返す。削除・切詰め・自動ローテーションは行わない。 | `tests/Invoke-ExecutionAdapterMetadataLogLimitTests.ps1`（`8f46ad3`で検証）、[docs/27](docs/27-core-privacy-review-summary.md) | 上限到達後に記録を継続する手段はない。容量監視、退避、保管方針は運用側で別途必要。 |
| 本文削除とtombstone記録の不一致を成功と誤表示する | 公開masterの既存制御。本文削除後にretentionログへtombstoneを書けない場合を `RETENTION_CLEANUP_PARTIAL` とし、`retention_tombstone_failure_count` を残し、参照状態を `REFERENCE_MISSING` として扱う。成功へ格上げしない。 | `tests/Invoke-ExecutionAdapterMetadataLogLimitTests.ps1` の `retention_log_failure_is_partial_not_success`（候補 `8f46ad3` で追加した検証）、`docs/21` | 複数ファイル間の原子性はない。削除済み本文は復元できず、tombstone欠落の補正は手動確認に依存する。PR #10が追加したのは容量満杯時の検証であり、原子性そのものの改善ではない。 |
| GitHub CIを運用端末のセキュリティ証明と誤解する | workflowはPowerShell 5.1構文・BOM、PSScriptAnalyzer、DPAPI非依存の合成試験を実行し、DPAPI依存試験を明示的に除外する。 | `.github/workflows/windows-powershell-5.1-check.yml`、`.github/scripts/Invoke-SumiGuardCiTestSuite.ps1`、`docs/25` | CIに運用ストア、実資格情報、恒久フック、DPAPI CurrentUser、実ホストのdeny尊重を持ち込まない。secret scanning、Dependabot、private vulnerability reportingは確認時点で有効と確認できない。 |
| 外部監査基準に対する証拠の真正性を過大評価する | schema 1、ハッシュ、時刻、状態、相関の意味を記録するが、限界を文書化する。 | `docs/19`、`docs/21`、`docs/24` | 署名、鍵管理、失効、受領証、Audit Integrity、改ざん不能な外部保管はmasterにない。PR #2の提案や将来設計を実装済みと扱わない。 |
| 強制モードが意図せず有効になり、開発操作を止める | 強制フックはMONITORフックと別スクリプトで、どこにも登録しない。設定は運用者の制御ディレクトリ（現在ユーザーとSYSTEMだけのACL、マーカー必須）の `enforcement.json` だけから読み、フック入力からは決めない。疑わしい設定はすべてMONITOR扱い。`ENFORCEMENT_OFF` を置けば次の呼び出しから止まる。強制するのは許可リストの経路だけ。 | `tests/Invoke-EnforcementControlSyntheticTests.ps1`、`tests/Invoke-EnforcementHookSyntheticTests.ps1`、`docs/36`、`docs/37`、`measurements/2026-10-28-gate4-operator-check.md` | 同じユーザー権限のプロセスは制御ディレクトリを書き換えられる。保存先の故障は強制経路の操作をすべて止める（意図した挙動）。実測は Claude Code の Bash 1経路だけ。 |
| ホストが deny に従わない、または版で挙動が変わる | deny は固定の `permissionDecision: deny` JSON で返し、終了コードは常に0。ホストが従ったかは別の測定で確かめる。 | `measurements/2026-10-23-claude-pretooluse-deny-gate2.md`、`measurements/2026-10-28-gate4-operator-check.md` | Claude Code の更新で仕様が変わり得る。PowerShell ツール経由の deny は未到達のまま（ゲート2の記録参照）。Codex は未測定。フックのタイムアウトでは遮断しない。 |
| 管理下プロセスの識別を偽装する | 本番アダプターが自ら起動した `Process` から取ったPID・開始時刻だけを `PROCESS_CONFIRMED` に昇格し、呼出し元や試験用の証拠は `PROCESS_EVIDENCE_UNTRUSTED` で止める。 | `tests/Invoke-ManagedProcessEvidenceTests.ps1`、`docs/40` | 同じPowerShellプロセス内のコードは識別の登録を偽造できる。終了後のPID再利用への完全な耐性はない。暗号学的・永続的な識別の証明ではない。 |
| 保存済みのNDJSON記録（events・failures・retention・assessments）が後から書き換え・削除・切り詰められる | `SumiGuard.LogIntegrity` と `tools/Invoke-SumiGuardLogCheckpoint.ps1` が、記録の先頭から最後の完結行までの素のSHA-256・バイト数・行数をチェックポイントとして返し、照合で `INTACT` / `MODIFIED` / `TRUNCATED` を返す。`success` は `INTACT` のときだけ true、照合できなかった場合は `verification_completed=false`。ストアのロックを取らず共有読取りで開き、書き手を待たせない。ツールはストアの中への保存（`CHECKPOINT_PATH_INSIDE_STORE`）と既存ファイルの上書きを拒否する。出力は固定コード・件数・SHA-256だけで、本文とパスを含まない。 | `tests/Invoke-LogIntegrityTests.ps1`、`docs/41` | 鍵のないハッシュなので、チェックポイントを記録の書き手が変えられない場所に保管したときだけ改ざんを示せる。作成前の変更と、作成後に追記された部分は保護されない。どの行が変わったかは示さない。本文ストア（`.sgb`）は対象外。ストアの中への保存の拒否はパス文字列の前方一致で判定する。運用端末の実ストアでの照合は未確認。 |
| Claude Code の設定へのフック登録が、他の設定を壊す、または強制フックを有効にする | `tools/Invoke-SumiGuardClaudeMonitorHookSetup.ps1`（`SumiGuard.HookSetup`）が登録するのは MONITOR フック（`hooks/Invoke-SumiGuardMonitorHook.ps1`、matcher `PowerShell`）だけで、強制フックは登録しない。運用者が必須引数 `-Action` と `-SettingsPath`（既定値なし）を付けて実行したときだけ動く。項目は `-File` の次の引数が `Invoke-SumiGuardMonitorHook.ps1` で終わるものだけで識別し、強制フックの項目には一致しない。書く前にSUMI Guardの項目以外の設定値が変わらないことを照合し、違えば `PRESERVATION_CHECK_FAILED` で止める。既存ファイルは退避してから一時ファイル経由で置き換えて読み戻し、読んだ後に設定が変わっていたら書かない。解除はストアと記録を消さない。 | `tests/Invoke-ClaudeMonitorHookSetupTests.ps1`、`docs/42`、`docs/28` | 登録後に Claude Code が実際にフックを呼ぶことは確かめない。運用端末の実設定への登録と `-InitializeStores`（DPAPIとACLに依存）はCIで未確認。書き戻しで設定ファイルの整形は変わる（元のバイト列は退避ファイルに残る）。設定形式が想定と違う場合は `HOOKS_SHAPE_UNSUPPORTED` で止まる。 |
| PowerShell ツール経路の宣言（`-TrustedPowerShellToolRoute`）が、実際とは違うシェルのコマンドを PowerShell として評価させる | 宣言は運用者の主張で、フック入力からは確かめられない。評価は「PowerShell 言語（版は未確認）」（`POWERSHELL_LANGUAGE` / 保存範囲 `POWERSHELL_COMMAND_V1`）として記録し、Windows PowerShell とは書かない。`CLAUDE_PRETOOLUSE` で tool_name が `Bash` なら宣言を拒否し、`-TrustedWindowsPowerShellRoute` と同時なら `ROUTE_ASSERTION_CONFLICT` でどちらも採らない。5.1 のパーサーで読めない書き方（pwsh 7 専用構文など）は `PARSE_INCOMPLETE` のまま。導入ツールは `-AssertPowerShellToolRoute` を付けたときだけ宣言を入れ、Lite は常に付ける（matcher `PowerShell` の項目だけ）。 | `tests/Invoke-ClaudeMonitorHookProfileSyntheticTests.ps1`、`tests/Invoke-CommandAssessmentTests.ps1`、`tests/Invoke-SumiGuardLiteTests.ps1`、`docs/45` | 実機の Claude Code の PowerShell ツールが pwsh 7 か 5.1 かは区別しない。pwsh 7 と 5.1 で挙動が違うコマンドの差は評価に反映しない。matcher を手で広げた場合、PowerShell 以外のツールの入力も宣言の下で評価される。 |

## 同じユーザー権限の AI が Guard 自身に触れる場合

STOP フック（[docs/51](docs/51-stop-pipeline.md)）が対象。AI は利用者と同じ権限で動くため、OS の権限では Guard の設定や承認を守れない。守っているのは、フックに届いた操作を規則 `SG-STOP-GUARD-TAMPER` で止めることだけである。この停止は承認できない。

| AI がしようとすること | 起きること | 根拠 |
|---|---|---|
| 標準の場所のフック設定・`~/.sumi/guard/` の書き換えや削除、`sumi-guard uninstall` | 止まる | [合成測定](measurements/2026-12-19-stop-rule-expansion-2.md) |
| `sumi-guard approve` を自分で実行する。`-Last` や、`Start-Process`・`script`・`tmux` を挟む形も含む | 止まる。ID なしの承認は、パイプで渡した `y` も受け付けない | [合成測定](measurements/2026-12-22-easy-approve.md) |
| 承認された後に操作やスクリプトの中身を変える | 照合が合わず、また止まる | `tests/Invoke-StopPipelineTests.ps1` |
| `~/.codex/config.toml` で hooks を無効にする、標準の場所以外の本体や設定を消す、プロセスを止める | **止まらない** | [守備範囲と限界](docs/70-scope.md) |
| 画面を操作して、本人の窓に承認の文字を打つ | **止まらない** | [残ること](measurements/2026-12-22-easy-approve.md#残ること) |
| フックを通らない経路や、別のプログラムから承認のファイルを直接作る | **止まらない**。承認のファイルに署名はなく、本人が作ったものと区別できない | 設計（`src/SumiGuard.Approval`） |

したがって「人だけが承認できる」とは言えない。言えるのは「フックに届いた、既知の形の自己承認を止める」までである。根拠の多くは実装と同じ人が考えた合成の例で、未知の書き方での精度は示さない。

## 残余リスクの扱い

- 未確認の経路は、成功・安全・実行済みへ補完せず、未検証または評価不能として残す。
- 実運用に接続する前に、本文保存方針、運用ストアのACL、DPAPIユーザー境界、フック登録、通知失敗、復旧手順を固定の合成データで別途確認する。
- fail-closedが必要な場合も既定MONITORは変更せず、opt-in の強制フックを運用者が経路を限って登録する。Codex 経路など [docs/26-enforce-recording-design.md](docs/26-enforce-recording-design.md) の未実測条件が残る経路では有効にしない。
