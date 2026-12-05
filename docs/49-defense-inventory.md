# S1 見張りの棚卸し

2026-12-05 JST。基点 master: `dbd45ae813c29a5702cf21634072d136227693bb`。
実装: Codex。対象は Windows PowerShell 5.1。

## 目的と境界

Claude Code・Codex の防御設定について、選択したローカルファイルの記載を1コマンドで読み取り診断する。
「設定あり」「不足」「未確認」を区別し、設定があるだけでは実際に操作を停止できると判定しない。

既存の `SumiGuardLite.ps1 SelfTest` は変更しない。SelfTest は固定イベントでフックを実行し、検査結果を保存する。
S1 は独立コマンドであり、SelfTest・フック・AI CLI・MCP・モデルを一切起動しない。設定・フック・権限・環境変数を変更せず、結果ファイルも保存しない。
記録・一覧・日報の新機能、Codex の停止実測、承認機能、Scannerの移動・導入、S2以降は含まない。

## 使い方

SUMI Guard のルートで実行する。実行ポリシーは変更しない。

```powershell
powershell.exe -NoProfile -File .\tools\Invoke-SumiGuardDefenseInventory.ps1 -ProjectPath C:\Dev\my-app
```

- `ProjectPath`: 調べるプロジェクト。省略時は現在のフォルダ。親階層やリンク先を自動探索しない。
- `UserProfilePath`: 利用者のホーム。省略時は `USERPROFILE`。
- `CodexHome`: Codex の設定フォルダ。通常は `CODEX_HOME`、未設定ならホームの `.codex`。
- `ClaudeConfigDirectory`: Claude Code の設定フォルダ。通常は `CLAUDE_CONFIG_DIR`、未設定ならホームの `.claude`。
- `UserProfilePath` を明示した場合、上の2つの環境変数は参照しない。fixtureから実ホームへ漏れて探索しないため。必要なら設定フォルダも引数で明示する。
- `OutputFormat Json`: 固定コードと件数をJSONで返す。大文字・小文字を区別せず、`json`・`JSON`も正常時・例外時ともJSONを返す。既定は日本語表示。
- 終了0は診断完了を意味し、防御が有効という保証ではない。不足・未確認があっても0で、防御合格ではない。内部失敗は終了2。

## 状態

- `CONFIGURED`／設定あり: この参照元に記載またはファイルが存在する。読み取り欄では読み取り成功を意味する。
- `MISSING`／不足: この参照元のファイル・該当項目・参照先がない、またはこの設定に明示的な無効化がある。
- `UNKNOWN`／未確認: 読み取り失敗、破損、対応外形式、設定の優先順位・信頼承認・実行結果などを確認できない。
- MCP登録がないことは防御の欠陥でも追加の推奨でもない。無効化されたサーバーも「登録」は存在する。
- 各AIの「実際の停止」は常に未確認。全体を「安全」「防御済み」にまとめない。

## 参照元と対応形式

Claude Code:

- 設定フォルダの `settings.json`、指定プロジェクトの `.claude/settings.json`・`.claude/settings.local.json` を個別に表示。
- `hooks.PreToolUse[].hooks[]` の `type=command` と空でない文字列 `command` を実行前フックの登録候補として数える。matcherの適用範囲や停止能力は推定しない。HTTP・promptなど対応外形式は未確認。
- `permissions.deny` の文字列配列を件数表示。規則本文と実際の適用範囲は表示・評価しない。
- `disableAllHooks=true` はその参照元の無効化として表示する。設定のマージや優先順位は解決しないため、最終有効状態は断定しない。
- MCPはホームの `.claude.json` の `mcpServers` と当該プロジェクトの `projects[project].mcpServers`、プロジェクトの `.mcp.json` を確認。プロジェクトは絶対パスを区切り文字・末尾区切り・Windowsの大文字小文字について比較。重複は未確認。

Codex:

- 設定フォルダと指定プロジェクトの `.codex` にある `hooks.json` を同じJSON構造で読み取る。
- Codexの版・信頼承認・無効化・プロジェクトの信頼状態は実測していない。JSON登録があっても有効状態は `CODEX_VERSION_TRUST_ENABLEMENT_UNVERIFIED`。
- 同じ2か所の `config.toml` は限定した形式のみ全文を確認し、`mcp_servers.<名前>` の宣言数を表示する。サーバー名・値は返さない。接続・認証・enabled・ツール権限は判定しない。
- TOML対応は、通常テーブル、単純キー、1行の文字列・真偽値・10進整数・その配列。テーブル名の引用は対応するが、エスケープを含む名前は対象外。複数行文字列、inline table、array of tables、dotted assignment、日時・浮動小数点などは未確認。1行でも解釈できなければ全体の推定を捨て、MCPなしとは判定しない。
- TOML内のフック、rules・管理要件のdenyは解釈対象外。破損と未対応を識別できないTOMLは `TOML_UNSUPPORTED_OR_INVALID`。

両AIとも、管理・システム設定、プラグイン、起動時指定、クラウド設定、追加親階層、linked worktreeの元checkout、実行中セッションへの適用は未確認として明示する。指定したホーム以外のアカウントは探索しない。MCPの登録が0でも、これらの参照元を含む「全登録なし」とは言わない。

## フックの参照先

- 単一のliteralコマンドだけを解析。PowerShellの `-File`、node/python/bash/shの先頭スクリプト、直接指定した実行ファイルが対象。
- ドライブ付き絶対ローカルパスだけ存在確認する。相対パス、シェル演算子、変数展開、inline code、複雑なwrapper、別args配列は未確認。
- 参照先の中身は読まず実行しない。インタープリターのPATH探索、実行権限、署名、内容の正当性は未確認。
- MONITOR／Enforcementのファイル名は参考分類だけ。ファイル名で停止能力や真正性を証明しない。
- UNC・デバイスパス・リンク・ジャンクションは追跡しない。設定はUTF-8（BOM可）、最大1MiB。読取りエラーは不存在に落とさない。
- 存在確認とopenの間の競合は完全には防げない。敵対的な同一ユーザーに対する隔離境界ではない。

## 秘密情報と検証

出力は固定のAI名・参照元ラベル・状態・理由・連番・件数だけ。コマンド、matcher、deny規則、MCP名、URL、パス、環境変数値、設定全文、例外のメッセージは返さない。JSONの `secret_values_included=false` だけで安全を証明せず、fixture出力でも検査する。

`tests/Invoke-DefenseInventoryTests.ps1` は専用一時フォルダのfixtureのみで、正常・未設定・欠落・破損・実ファイルの排他ロックによる読み取り失敗を確認する。ACLを変更せず、フックの実行検知用ファイルが作られないこと、入力ファイルのハッシュが変わらないことも検査する。実ユーザーの設定・フック・ストアは使わない。既存SelfTestは従来のfixture試験で回帰確認する。

検証結果は `measurements/2026-12-05-s1-defense-inventory.md` に記載する。

## 今回の実装判断

- 既存SelfTestの挙動を保持するため、独立コマンドを追加した。
- 全設定の合成やCodexの信頼状態を推測せず、参照元別の証拠と限界を返す。
- 依存パッケージを導入せず、TOMLは限定対応とした。未対応形式は未確認へ倒す。
- 出力にフルパス・サーバー名も出さず、固定ラベルと連番で指す。
- 終了コードは診断の成否に限定し、防御の採点には使わない。

## 参照した公式仕様（2026-12-05確認）

- [OpenAI Hooks](https://learn.chatgpt.com/docs/hooks): hooks.jsonの場所と非管理フックの信頼承認。現在の端末での有効性は別。
- [OpenAI Configuration Reference](https://learn.chatgpt.com/docs/config-file/config-reference): MCPの設定と登録・有効化の区別。
- [Claude Code Hooks](https://code.claude.com/docs/en/hooks): PreToolUseの構造とdisableAllHooks。
- [Claude Code MCP](https://code.claude.com/docs/en/mcp): user/local/projectの保存先。
