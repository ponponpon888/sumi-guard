# AssessmentView の合成試験と静的確認

確認日：2026-11-29（日本時間）

執筆AI・確認AI：ChatGPT Work Mode（テスト作成と独立レビューは並列担当を含む）

## 対象と環境

- 基点：GitLab `shingokumon-group/sumi-guard` の `master`、`7511fae92ba576654b4a34203fecfeb846b5f4b2`。
- 今回追加：`SumiGuard.AssessmentView` と専用テスト。既存の評価・ストア・強制判定モジュールは変更していない。
- 実行環境：Linux x64 / Debian 13、PowerShell 7.6.6（Core）。ユーザーのWindows PCではない。
- 静的解析：PSScriptAnalyzer 1.25.0。
- 関連する基点ファイルをGitLabから取得した限定スナップショットで実施。取得したファイルは、GitLabが返したSHA-256とGit blobのSHA-1に一致した。完全なリポジトリをcloneして全試験を実行したものではない。
- PowerShellは [Microsoft公式アーカイブ](https://github.com/PowerShell/PowerShell/releases/download/v7.6.6/powershell-7.6.6-linux-x64.tar.gz) を作業用ディレクトリに展開し、公式 `hashes.sha256` と一致を確認。システムへ導入していない。
- PSScriptAnalyzerは [公式Galleryの1.25.0](https://www.powershellgallery.com/packages/PSScriptAnalyzer/1.25.0) を作業用ディレクトリに展開し、公式パッケージメタデータのSHA-512と一致を確認。CurrentUser・システムへのInstallは行っていない。

## 機能試験

実行したもの：`tests/Invoke-AssessmentViewTests.ps1` をPowerShell 7.6.6の `-NoLogo -NoProfile -NonInteractive -File` で起動。

最終結果：**34件中34件成功、失敗0件、終了コード0**。

- 4つの評価状態と固定理由を保持し、許可・承認・実行の証拠へ変換しない。
- 記録の成否を扱う `ALLOW / MONITOR_ONLY` オブジェクトを評価レコードとして受理しない。
- 入力オブジェクトを変更せず、出力の指摘配列や要素を変更しても入力へ影響しない。
- 未知の形式版・状態・ルール、不正な型・日時・ID、欠落・余分なプロパティ、出所と関連IDの形の不整合を拒否する。
- 架空の本文や承認情報を追加しても返さない。PowerShellの全出力ストリームを捕捉して確認した。
- ScriptPropertyを持つルート・指摘オブジェクトではgetterを呼ばない。
- 入力の文字列・配列に付いた拡張プロパティのgetterを呼ばず、出力文字列にも拡張プロパティを持ち越さない。
- JSON由来のInt64を受け入れ、UTC時刻の文字列表記を保つ。

実資格情報、実ログ、運用ストア、Windowsの設定、実フック、外部APIはテスト入力に使用していない。

### レビューで見つけた問題と回帰確認

最初の30件は成功したが、独立レビューで、文字列の `Length`、配列の `Rank` / `Length` に付けたPowerShellの拡張getterが実行されるケースを見つけた。また、入力の拡張文字列をそのまま出力へ入れると拡張プロパティも残った。

これを確かめる4件を追加し、修正前は **34件中30成功・4失敗、終了コード1** を確認した。該当モジュールのSHA-256は `6d5b6875dac61adc813223743e9bfbe977f955c084d67610e1ca44d3f9670ffb`。

型の確認後に通常のstringへ取り出し、配列は `PSBase` 経由でCLRのプロパティを読み、出力の文字列も拡張情報を持ち越さないようにした。nullableなIDと理由はnullを保つ。修正後に同じ34件を実行し、すべて成功した。

## 静的確認

- 新規モジュール・manifest・専用テストの3ファイルをPSScriptAnalyzer 1.25.0で確認。**解析エラー0件、指摘0件、終了コード0**。ルールの除外や基準値の緩和はしていない。
- `PSUseCompatibleSyntax` に `TargetVersions=5.1` を指定し、新規3ファイルと既存CIランナーへの1行追加を確認。**互換構文の指摘0件、終了コード0**。検査が有効であることを、5.1非対応のnull合体演算子を含む固定文字列で指摘1件になる対照試験により確認した。
- 新規 `.psm1`・`.psd1`・`.ps1` はASCIIのみ・UTF-8 BOMなし・LF。既存CIランナーは元のBOMを保持し、対象試験一覧への1行追加だけ。
- この静的確認はWindows PowerShell 5.1で実行した結果ではない。

初回の静的解析では関数名とヘルプの指摘に加えて、解析器のNullReferenceが1回出た。関数名とヘルプを修正した後、独立した診断と最終解析の両方で解析エラー0件となった。初回の内部エラーの原因は特定していない。エラーを無視して合格扱いにしたものではない。

## 最終試験対象のSHA-256

- `src/SumiGuard.AssessmentView/SumiGuard.AssessmentView.psm1`：`e621b0b668fc1193d5e7c2e973103691ba08e709cb24a7fe8c0391a2111ccc6d`
- `src/SumiGuard.AssessmentView/SumiGuard.AssessmentView.psd1`：`c017bffe7ff51b27be67d90ab488f87cdfa05a1f438143b58b6c1ab331d3cb18`
- `tests/Invoke-AssessmentViewTests.ps1`：`25d0a10ce240d063c89e82f957516c6f3462878ab54d42e672bcc9038560a3ef`
- `.github/scripts/Invoke-SumiGuardCiTestSuite.ps1`：`193149f23a31bf374ab99e1f7668b704924d8e6046b8e520a7107f4ee42a5500`

## 未実施・この結果から言えないこと

- Windows PowerShell 5.1での実行、WindowsのDPAPI・ACL、ユーザーPCの実フックは未検証。
- 既存CIランナー全体とリポジトリの全試験は実行していない。GitLabのCI定義を追加・起動したものでもない。
- スマホでの実表示、通知、人の承認画面、Orchestra・ai-workforceとの接続は未実装・未検証。
- 形式の検査は入力の真正性を証明しない。変換成功、検出なし、記録のALLOWは、操作の安全や実行の許可を意味しない。
- この変更は既存の評価結果を表示用に取り出す部分だけであり、Issue #1のSecret Scanner / pre-pushや、Issue #3の行動全体の承認を完了させるものではない。

次の確認はWindows PowerShell 5.1で専用テストとリポジトリ所定の構文・静的解析を実行すること。結果をこの記録へ追記し、取り込み可否を判断する。
