# S1 見張りの棚卸し — ローカル検証

2026-12-05 JST／実装・確認：Codex。

## 対象

- 基点はGitLabで読み取り確認した master `dbd45ae813c29a5702cf21634072d136227693bb`。
- 新規ブランチ `feat/s1-defense-inventory-20261205`。
- worktree `C:\Users\kuron\sumi-guard-s1-inventory-20261205`。下記のローカル検証後、同じS1変更をDraft MRへ提出する。
- S1の独立モジュール・CLI・fixture試験・仕様書、CI対象一覧・README・CHANGELOGのみ。
- 既存SelfTest・Liteの実装とテストに差分なし。Scanner用worktreeの4ファイルは対象外。

## 確認した結果

- 新規fixture試験は最終25/25成功、exit 0。正常・異常に加え、JSONの最上位配列、フック形式の混在、不正なTOMLのMCP構造、UNC参照、引用文字列に隣接するシェル断片を検査。
- Windows PowerShell `5.1.26100.10068` の構文・文字コード検査：129ファイル、指摘0、exit 0。
- テスト一式は37本すべて成功、既定除外6本、failures空、exit 0。既存SelfTest・Lite・Scanner・GitHookの回帰試験を含む。
- 初回の全体試験開始時のS1は24ケース。その後、隣接シェル断片を未確認にする修正と解析指摘の修正を行い、構文検査・S1単体25ケースを再実行して成功した。さらに下記の最終確認で、現在の最終コードを対象に全体37本を再実行して成功した。
- `git diff --check` は指摘0。
- 新規試験は専用一時フォルダのfixtureのみ。正常・未設定・参照先欠落・設定破損・実ファイルの排他ロックによる読み取り失敗を確認。読取り失敗のためにACLを変更していない。
- TextとJSONの両方で合成秘密値、フルパス、サーバー名、URLが出ないことを確認。実行されたら印を残すfixtureフックは実行されず、入力ファイル群のハッシュと件数も不変。
- 本ツールの実ユーザー設定に対する実行はしていない。

## 実装判断・制約

- 既存SelfTestはフックを実行して結果を保存するため変更せず、S1の独立した読み取り専用コマンドを追加した。
- 依存パッケージを足さず、CodexのTOMLは仕様書に記載した限定形式を全文確認する。対応外・破損の区別がつかない場合は未確認へ倒す。
- Codexのrules・管理要件のdeny、TOML内のフック、信頼承認、インストール済み版、実行中の有効状態は未確認。hooks.jsonに登録があっても停止可能とは判定しない。
- 管理・プラグイン・クラウド設定、追加親階層、元checkout、起動時指定の合成、実際の停止・MCP接続・実行権限は測定していない。
- 独立コマンド、限定したパス解釈・TOML対応、固定ラベルのみの出力、診断完了を示す終了0は今回の実装判断。詳細は [仕様書](../docs/49-defense-inventory.md)。
- 初回実装・最終再検証の段階では、コミット・push・MR作成・フック登録・共有記録のリモート更新を行わなかった。その後、利用者からS1のコミット・push・master宛てDraft MR作成の指示を受けた。フック登録・マージは対象外。

## 初回検証結果

指定されたリポジトリの検証スクリプト3本を、Windows PowerShell `5.1.26100.10068` で構文・テスト一式・静的解析の順に実行し、すべてexit 0を確認した（2026-12-05 13:35 JST）。

| 検証 | 結果 |
| --- | --- |
| 構文・文字コード | 129ファイル、指摘0 |
| テスト一式 | 37本成功、既定除外6本、失敗0 |
| 最終S1 fixture再検証 | 25/25成功 |
| PSScriptAnalyzer 1.25.0 | Error 0、Warning 80、Information 97、基準超過0 |
| 差分の空白検査 | `git diff --check` 指摘0 |

解析のWarning・Informationは既存コード由来で、基準値の変更・指摘の抑制はしていない。解析の初回出力が長く終了結果を取得しきれなかったため、ログ保存して再実行し、success=trueとexit 0を確認した。テスト・解析ログの書き込みはサンドボックスに一度拒否されたため、承認付きで再実行した。拒否された実行を成功件数には含めていない。

```powershell
powershell.exe -NoLogo -NoProfile -NonInteractive -File .\.github\scripts\Invoke-SumiGuardSyntaxCheck.ps1
powershell.exe -NoLogo -NoProfile -NonInteractive -File .\.github\scripts\Invoke-SumiGuardCiTestSuite.ps1
powershell.exe -NoLogo -NoProfile -NonInteractive -File .\.github\scripts\Invoke-SumiGuardAnalyzerCheck.ps1 -FailOnSeverity Error
```

最終差分確認で、元の `C:\Dev\sumi-guard` は変更なし。Scanner worktreeの未コミット4ファイルは作業前後のSHA-256が一致し、内容・位置・変更状態を保持した。既存SelfTest・Liteの実装と試験にも差分はない。コミット・push・MR・共有記録のリモート更新は行っていない。

## 最終コードの再検証（最終結果）

2026-12-05 14:05 JST、Windows PowerShell `5.1.26100.10068` で、現在の最終コードを対象に `Invoke-SumiGuardCiTestSuite.ps1` を既定引数で再実行した。終了0、success=true、failures空、37本すべてexit 0かつreported_success=true。S1も全25ケース成功。

| 比較項目 | 前回 | 今回 |
| --- | --- | --- |
| 実行スクリプト数 | 37 | 37 |
| 成功スクリプト数 | 37 | 37 |
| 既定除外数 | 6 | 6 |
| 全体試験内のS1ケース数 | 24 | 25 |

実行対象名と順序、除外対象名と理由は、前回と今回の最終JSONを比較して完全一致した。S1内の1ケース増加は、前回の全体試験後に追加済みだった引用文字列に隣接するシェル断片の検査であり、今回コードを追加したものではない。

除外6本の理由も変更なし：

- `Invoke-LocalStoreTests.ps1`、`Invoke-ExecutionAdapterIntegrationTests.ps1`、`Invoke-ReadOnlyCliTests.ps1`：DPAPI CurrentUserに依存。
- `Invoke-LocalStoreOperatorHardeningTests.ps1`：利用者端末上のDPAPI blobとmaster keyを対象とする別のoperator確認。
- `Invoke-ManagedProcessEvidenceRealSmokeTests.ps1`、`Invoke-ManagedProcessEvidenceFailureSmokeTests.ps1`：実プロセスを起動する別CIジョブのsmoke試験。既定の合成入力／DPAPI非依存一式には含めない。

再実行の前後で、worktreeのGit管理対象・未追跡対象ファイルの一覧とSHA-256が一致した。テスト後はこの検証記録と仕様・READMEの説明だけを更新し、コード・テストは変更していない。構文・静的解析の数値は上記の初回検証結果であり、今回は既定テスト一式の再実行を行った。

仕様書の「使い方」に既にあった終了コードの注意を確認し、仕様書とREADMEで「終了0は診断完了を意味し、防御が有効という保証ではない」と明確化した。実環境での停止能力・Codexの有効状態などの未確認事項は解消したと扱わない。

再実行ログ：`C:\Users\kuron\sumi-guard-s1-final-test-suite-20261205.log`（ローカルのみ）。実ユーザー設定を使う診断・設定変更、S2追加、プロジェクトのコミット・push・MR作成は行っていない。

## Draft MR提出前の照合

2026-12-05 JST。GitLabのmasterは基点SHAのまま。最終全体試験の開始時に保存したファイル一覧・SHA-256と現在のファイルを比較し、差分は仕様・README・本検証記録の文書3ファイルのみ。コードとテストは同一で、上記の構文・全体37本・静的解析の結果を最終コードの結果として使用する。同じコードの重複試験は行わない。

GitLabのCI設定は既定の `.gitlab-ci.yml` で、Auto DevOpsは無効。workflowは手動web/API実行とリリースタグだけを許可し、通常のブランチpush・MRでは起動しない。ローカルのpre-commit／pre-pushフックは未登録。CIは未実行であり、ローカル検証と区別する。コミットの完全SHAとCI状態はDraft MR本文に記載する。

## OutputFormatの大文字・小文字修正後（最新の最終結果）

2026-12-05 JST、執筆・確認：Codex。Draft MR !16の初版コミット `34f17fb6839d47f7f08e64ff0cb6811f3831e0de` に対する修正。

`ValidateSet('Text', 'Json')` は `json`・`JSON` を受理するが、通常時とcatch内で `-ceq 'Json'` を使っていたため、JSON指定でもテキストになっていた。CLIの2か所を `-ieq 'Json'` に修正した。設定診断・終了コードの意味・既存SelfTestは変更していない。仕様の使い方にも大文字・小文字を区別しないことを明記した。

fixtureに以下の4ケースを追加。正常時は実CLIと合成設定で、例外時はCLIだけを使い捨てフォルダへコピーし、モジュール不在でcatchを通す。実ユーザー設定・本体モジュール・フック・権限は変更しない。

| OutputFormat | 経路 | JSONとしての解析 | 終了コード・内容 |
| --- | --- | --- | --- |
| `json` | 正常 | 成功 | 0、completed=true、AI 2件 |
| `JSON` | 正常 | 成功 | 0、completed=true、AI 2件 |
| `json` | 例外 | 成功 | 2、completed=false、INVENTORY_FAILED |
| `JSON` | 例外 | 成功 | 2、completed=false、INVENTORY_FAILED |

すべての追加出力を既存の秘密値・パス・サーバー名・URL非出力チェックにも含めた。

修正後の最終コードをWindows PowerShell `5.1.26100.10068`で検証：

- 構文・文字コード：129ファイル、指摘0、exit 0。
- S1単体：29/29成功、exit 0。
- 既定の全体テスト：37/37成功、失敗0、除外6本、exit 0。全体試験内でもS1は29/29成功。
- 前回と実行対象名・順序・除外対象名・理由は完全一致。除外はDPAPI/operator依存4本と別smoke試験2本で、上記の既定除外一覧から変更なし。
- PSScriptAnalyzer 1.25.0：Error 0、既存Warning 80・Information 97、基準超過0、新規S1指摘0、exit 0。基準値・抑制は変更していない。
- 全体試験前後のファイル一覧とSHA-256は一致。検証後は本記録だけを追記し、コード・テストは変更していない。
- Scanner worktreeの未コミット4ファイルは初回からSHA-256一致、変更状態も保持。元のLite作業コピーも変更なし。実ユーザー設定を使う診断は行っていない。

ログ（ローカルのみ）：`sumi-guard-s1-json-case-test-suite-20261205.log`、`sumi-guard-s1-json-case-analyzer-20261205.log`（いずれも `C:\Users\kuron` 配下）。コミット直前のGit indexの秘密情報検査と最終SHAはMR本文にも記載する。CIは未実行。終了0は診断完了であり防御の有効性を保証せず、実ユーザー環境での停止能力は引き続き未確認。
