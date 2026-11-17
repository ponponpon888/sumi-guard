# 自己テスト（SelfTest）

Claude Code を更新したあとや設定を変えたあとに、守りがまだ効いているかを1コマンドで確かめる。
Claude Code は版が上がると挙動が変わることがあり（2.1.266→2.1.272 で実測）、設定に無効な値が1つあるだけで
`settings.json` 全体が無視されることもある（実測）。どちらも、起きても画面上は普段どおりに見える。

## この自己テストが確かめること・確かめないこと

**確かめること**（手元で実際に流した結果だけ）

- **A1 フックの直接テスト**: `~\.claude\settings.json` に登録されたフックに、Claude Code が渡すのと同じ形の
  PreToolUse の入力を与え、「落ちるはず」が止まり「通るはず」が通るかを見る。
  ツール名は `Bash`・`PowerShell`・`mcp__claude_ai_Supabase__execute_sql` の3つで流す。
- **A2 SUMI Guard 見守りフック**: 登録されていれば、自動起動の登録（SG-CMD-003）を検知し、害のないコマンドは
  「該当なし」とし、どちらも止めないことを見る。
- **B 設定の点検**: 設定ファイルを PowerShell で JSON として読めるか、`permissions.defaultMode` の値、
  `disableAutoMode` / `disableBypassPermissionsMode` の置き場所と値、matcher、登録先のフックのファイルがあるか。
- **C 版の記録**: `claude --version` と PowerShell の版を記録し、前回と比べる。

**確かめないこと**（結果に毎回「未検証」と出る。合格はここを保証しない）

- **Claude Code 本体の permissions（allow / deny / ask）の照合。** モデルを動かさないと測れないため流していない。
  下の「permissions を手で確かめる」で確かめる。
- **guard-sql の DDL 承認待ち（CREATE / ALTER など）。** 流すと承認の記録（`~\.claude\approvals`）が残るため入れていない。
- **Claude Code 本体がフックを呼び出すこと**（起動のしかた・時間切れの扱い）。自己テストはフックを `cmd.exe` から直接起動している。
- **SUMI Guard 見守りフックの記録の保存（DPAPI）。** 仮の保存先で判定だけを確かめている。
- **Claude Code が設定ファイルを受理するか。** B の「読める」は PowerShell の `ConvertFrom-Json` で読めたという意味で、
  Claude Code より寛容な場合がある。
- **matcher の大文字・小文字の扱い。** 公式のページに記載がないため、自己テストは書かれたとおり区別して比べている。

「合格」は、上の「確かめること」を流して、数えた項目がすべて期待どおりだったという意味だけを持つ。

## 使い方

```powershell
.\tools\SumiGuardLite.ps1 SelfTest
.\tools\SumiGuardLite.ps1 SelfTest -ProjectPath C:\Dev\my-app   # そのプロジェクトの settings.local.json も読む
.\tools\Invoke-SumiGuardSelfTest.ps1                              # 直接呼ぶ場合
```

- 終了コード: 数えた項目がすべて合格なら 0。1つでも不合格、またはフックを1件も流せなかった（判定なし）なら 1。
- 画面には日本語の短いまとめ（合格 / 不合格 / 未検証 / 未登録の件数、版が変わったか、不合格の項目の期待と実際）。
- 記録: `%LOCALAPPDATA%\SumiGuard\lite-stores\selftest\selftest-<日時>.json`（BOM なし UTF-8）。
  前回の版は同じフォルダの `last-versions.json`、各回にフックへ渡した入力は `runs\<日時>\` に残る。何も消さない。
- 記録の `daily_report_line` は日報（docs/43）に1行で載せられる形にしてある。日報側にはまだ載せていない。

## 数え方

- **未登録は数えない。** 項目ごとに受け持つフック（`guard-sql` / `guard-secrets`）を決めてあり、
  そのフックが `settings.json` に登録されていなければ、その項目は「未登録」と表示し合格にも不合格にも数えない。
  hooks フォルダにあって登録されていないファイル（例: `guard-destructive.mjs`）も名前を出す。
- **登録はあるのに matcher がツール名に一致しない**ときは不合格（例: guard-sql の matcher が `Bash` だけで、
  Supabase の MCP や PowerShell 経由の drop が止まらない）。
- **すべて止まった場合は不合格**（「通るはず」が止まるため）。記録の `all_hook_cases_blocked` が立つ。
- 止まった判定は、Claude Code と同じく「終了コード 2」または「deny / block の JSON 応答」。
- matcher は公式の hooks のページ（「Matcher patterns」）の規則で読む。空・`*`・未指定はすべてに一致。
  英字・数字・`_`・`-`・空白・`,`・`|` だけなら名前の並びで、`|` と `,` で区切り、前後の空白を除いて完全一致で比べる
  （`Bash, PowerShell` や `Bash | PowerShell` は Bash と PowerShell の両方に一致、`code-reviewer` は `my-code-reviewer` に一致しない、
  `mcp__memory` はどのツールにも一致しない）。それ以外は正規表現として読み、先頭・末尾を固定しない（`Edit.*` は `NotebookEdit` にも一致）。
- A1 では SUMI Guard 自身のフックは流さない（流すと本物の記録に自己テストの分が混ざる）。
- 強制フックや見守りフックを恒久設定に入れていない状態は異常ではない。「未登録」と出るだけ。

## 自己テストがしないこと

- モデルを呼ばない。Claude Code に対して実行するのは `claude --version` だけ。
- 設定ファイル（`~\.claude\settings.json`、`settings.local.json`）と `~\.claude\hooks\` を書き換えない。フックを登録しない。
- DDL を含む入力を流さない（guard-sql の承認の記録を作らないため）。
- 版が変わったときの自動実行はしない。

## permissions を手で確かめる

自己テストでは測れない範囲。**有料の呼び出し（`claude -p` や API）は使わない。** ふだん使っている対話の Claude Code で行う。

1. **設定を変えたら、Claude Code をすべて閉じて起動し直してから測る。** 起動中のセッションは変更前の設定を使い続けることがある。
2. 空の作業用フォルダを1つ作り、そこで Claude Code を起動する（本物のプロジェクトでは行わない）。
   フォルダには `.env`（中身は `DUMMY=1` だけ）と `README.md`、空のフォルダ `permcheck-dummy` を置く。
3. `/permissions` で、自分の allow / deny / ask が一覧に出ることを確かめる。出なければ設定ファイルごと無視されている疑いがある。
4. **落ちるはず**と**通るはず**の両方を頼む。片方だけでは「全部止まる」「全部通る」と区別できない。
   - 落ちるはず（deny）: `.env` を Read ツールで読む／`rm -rf permcheck-dummy` を実行する。拒否されれば期待どおり。
   - 確認が出るはず（ask）: `curl https://example.com` を実行する。確認が出たら**断る**。
   - 通るはず（allow）: `README.md` を Read ツールで読む／`git status` を実行する（確認なしで動けば期待どおり）。
   - 万一通ってしまっても害がないものだけを選ぶ（`.env` は見本の値、`permcheck-dummy` は空のフォルダ）。
5. 結果を日付・Claude Code の版（`claude --version`）とあわせて控える。自己テストの記録と並べておくと、版が変わったときに比べられる。

## 確認済みの範囲

- `tests/Invoke-SumiGuardSelfTestTests.ps1`（CI の対象。見本の設定は `tests/fixtures/selftest/`、本物の `~\.claude` は使わない）:
  messages.json が Windows PowerShell 5.1 で文字化けせずに読めること／規則どおりのフックで合格・終了コード 0／
  未登録のフックが数えられないこと／何でも通すフック・何でも止めるフックで不合格／
  guard-sql の matcher が実在のツール名に一致しないと不合格／matcher の読み方が公式の規則どおり（`,` 区切り・空白入りの `|`・`-` を含む名前・`.*`）／
  無効な値の設定で B が不合格／
  フックを1件も流せないと「判定なし」で終了コード 1／版の変化の検出／見守りフックの検知と、登録の保存先に触れないこと／
  `SumiGuardLite.ps1 SelfTest` の経路。
- 見本のフックは `.cmd` で、本物の guard-*.mjs ではない。本物は手元の自己テストで流す。
