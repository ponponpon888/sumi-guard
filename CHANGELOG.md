# Changelog

All notable changes to SUMI Guard. Dates are JST. Each release links the
measurement records that back its claims; a claim without a record is not made.

## [0.10.0-preview] - 2026-12-25

問題のない操作まで止めてしまう誤検知と、承認が効かないことがある不具合を直しました。

- **止めない** — `.ps1` の中で変数から始まる行（`$_ -and $_.Name`、`$result`、`$n += 1`、`$list | Sort-Object` など）。PowerShell では値を読むだけで、実行にはなりません。`& $x`、`$x | iex`、`$x | bash` など、同じ文に実行する形があれば今までどおり止めます。
- **承認が合わない不具合** — 長い検査が予算（1,500ms）で切れると、同じ操作でも承認の照合が合わないことがありました。承認できる停止が見つかった操作は、上限（6,000ms）まで検査して照合をそろえます。上限でも終わらないときは、承認が合わないことがあると画面に出します。

[合成測定](measurements/2026-12-24-expression-and-approval-hash.md)。Windows PowerShell 5.1 では、停止の判定と承認の画面を確認しました。Windows での導入・上書き更新と、実際の Claude Code・Codex での停止と承認の操作は未確認です。

## [0.9.0-preview] - 2026-12-22

承認の操作を短くしました。

- **ID なしの承認** — `sumi-guard approve` だけで、止まっている操作を見て `y` で承認できます。複数あるときは番号で選びます。`-Last`（`--last`、`last` も同じ）は一番新しい1件だけを出します。`sumi-guard approve <ID>` も今までどおり使えます。
- **結果の表示** — 承認できたか、できなかった理由（ID の形が違う、期限切れ、使用済みなど）を日本語で出します。`sumi-guard status` に、承認待ちと、まだ使っていない承認を出します。
- **直した不具合** — 依頼が2件以上あると一覧の表示が崩れる。期限切れの依頼の ID をもう一度案内する。PowerShell 7 でフックを動かすと、日本時間では承認がすぐ期限切れになる（Windows の標準の登録は 5.1 なので対象外）。
- **守りを強めた** — AI が `sumi-guard -Command approve` のようにオプションを先に書く形や、`Start-Process`・`script`・`tmux` などを挟んで承認する形も止めます。ID なしの承認は、パイプで渡した `y` を受け付けません。承認は今までどおり1回だけ・10分です。

[合成測定](measurements/2026-12-22-easy-approve.md)。Windows PowerShell 5.1 では、停止の判定、テスト一式、承認の画面を[確認しました](measurements/2026-12-24-windows-v090-check.md)。Windows での導入・上書き更新と、実際の Claude Code・Codex での停止と承認の操作は未確認です。

## [0.8.0-preview] - 2026-12-20

テスト用の文字列をファイルに書くだけで止まる誤検知を直しました。

- **止めない** — シェルで中身をファイルに書くだけの操作。`cat > f <<'E'`、`tee f <<'E'`、`echo`・`printf` の `> f`、文字列をファイルに書くだけと確かめられる Python・Node のコード。
- **止める（今までどおり）** — 中身が実行される操作。`bash <<'E'`、`psql <<'E'`、`| bash`、`| psql`、`eval` など。
- **書いた後の実行** — 書いたスクリプトを覚えておき、同じコマンドの中や、同じセッションの後のコマンドで実行するときに中身を調べて止めます。2行目以降にある `bash x.sh` や `psql -f x.sql` も調べます。以前は1行目だけでした。
- **流し込み** — `cat x.sh | bash`、`bash < x.sh`、`cat x.sql | psql`、`mysql < x.sql`、`sqlite3 app.db < x.sql`、`Get-Content x.ps1 | iex` のように、ファイルの中身を流し込んで実行する形も、中身を調べて止めます。
- **MCP** — ファイル、コミット、Issue などを保存する道具では、本文にある SQL だけでは止めません。DB を操作する道具と、種類の分からない道具は今までどおり調べます。
- 鍵の規則（SECRET-*）、SUMI Guard 自身の保護、`eval "$x"` のような中身不明の実行の規則は弱めていません。

停止コーパス1,276件で見逃し0・誤検知0。STOP パイプライン69/69。止まらない形も含めて[測定記録](measurements/2026-12-20-write-only-fp.md)に書きました。

まだ止まらない形: 別のセッションをまたぐ鍵の移動、`{ cat x.sh; } | bash` のような囲み、`xargs` や `while read` で1行ずつ実行する形、標準入力で渡す Python の組み立てたコマンド、`getattr` などの間接呼び出し、`if …; then . x.sh; fi` の中の読み込み。実際の Claude Code・Codex での v0.8.0-preview の動作は未確認です。[対応範囲と限界](docs/70-scope.md)をご覧ください。

## [0.7.0-preview] - 2026-12-20

- **Sourced scripts** — `source x.sh` and `. x.sh` (also `. .\x.ps1`) are read and checked like `bash x.sh`. For shell profiles such as `~/.bashrc` and a venv `activate`, `eval` inside the file is recorded as unverified instead of stopped, and alias definitions are not treated as execution.
- **Python** — fixed values are followed within one file: variables, lists, `+`, `join`, `split`, f-strings, `append` and `extend`, then passed to the existing rules when they reach `subprocess` or `os.system`. In `python -c`, a command that cannot be resolved stops with `SG-STOP-DYNAMIC-EXEC` (approvable). In a file it is recorded as unverified.
- **psql files** — `psql -f`, `--file` and `<` read the SQL file and apply the SQL rules. `\i`, `\ir` and `\!` inside it are followed.
- **Mirror push** — `git push --mirror` stops with `SG-STOP-GIT-DESTRUCTIVE` (approvable). `--dry-run` passes.
- **Time limit** — a stop found before the inspection budget runs out is now kept. Before, a slow script in the same command could let an already detected operation through. Inspection also ends early once a stop that cannot be approved is found.
- **Slow or busy computers** — the first 64 units of work (script lines plus commands) are now checked up to a hard limit of 6,000 ms instead of the 1,500 ms budget. Before, one-time start-up work in a new process could use up the budget on a busy computer, and a dangerous command in a very short script passed.

The 1,116-case Linux corpus gave 0 misses and 0 false positives on the fixed cases. STOP pipeline 66/66. See [measurements](measurements/2026-12-20-close-gaps.md).

Out of scope: moving a key to another file and sending it from a different session. Still not stopped in the separate synthetic limitations: SQL piped into psql, Python passed on standard input, indirect Python calls, and `source` inside shell control structures. Windows v0.7.0-preview use is unverified. See [scope and limits](docs/70-scope.md).

## [0.6.0-preview] - 2026-12-19

- **Command name** — use `sumi-guard` for status, doctor, test, approve, update and uninstall. The optional `sumi` alias is installed only when no other command with that name is on PATH. An update preserves other tools' files and state. Guard-owned events move to `~/.sumi/guard/events`.
- **Self-protection** — `SG-STOP-GUARD-TAMPER` distinguishes searches and quoted data from actual approval/uninstall invocation and writes to Guard's files.
- **Script inspection** — local shell and PowerShell files, fixed Python/Node child-process calls, npm/pnpm scripts and simple make recipes are checked using the existing rules. The stop message includes a file and line, and approval is bound to inspected content.
- **Assembled commands** — inspect fixed base64 and echo pipelines into shells and PowerShell `EncodedCommand`. `SG-STOP-DYNAMIC-EXEC` stops unresolved eval, Invoke-Expression and variable shell commands, with one-use human approval.
- **Session tracking** — bounded temporary observations of planned script writes and key-file copy/redirection destinations let Guard check later execution or transfer in the same session. Unreadable or oversized inputs and timeouts are recorded as unverified; an exhausted inspection time budget passes through.
- **Unsigned preview upgrade** — use the new one-line installer with the ZIP SHA256 pinned in the command. The Linux release gate tests the previous published archive and an in-place upgrade.

The 1,063-case Linux corpus gave 0 misses and 0 false positives on the fixed cases; the direct-rule baseline had 34 misses and 1 rule-ID false positive. STOP pipeline 63/63. See [script-inspection measurements](measurements/2026-12-19-script-inspection.md) and [command-name measurements](measurements/2026-12-19-windows-daily.md).

Still not stopped in the separate synthetic limitations: `source` of a shell script, Python variable/concatenation-based command construction, `psql -f`, and `git push --mirror`. Arbitrary library code, complex dynamically generated commands, make includes/variables, other-session transfers and changes after inspection remain outside complete coverage. Windows v0.6.0-preview live use and Windows-exclusive tests are unverified. See [scope and limits](docs/70-scope.md).

## [0.5.0-preview] - 2026-12-19

More operations are stopped than in v0.4.0-preview. Rules marked "not approvable" cannot be let through with `sumi approve`.

### New stop rules

- `SG-STOP-GUARD-TAMPER` (not approvable) — changing or deleting SUMI Guard, its hooks in `~/.claude/settings.json` and `~/.codex/hooks.json`, or `~/.sumi/`, and the agent running `sumi approve` or `sumi uninstall`.
- `SG-STOP-SECRET-SEND` (not approvable) — sending key files or the list of environment variables to another host.
- `SG-STOP-SECRET-COPY` — moving key files to another name or into an archive.
- `SG-STOP-SECRET-MCP` — passing a string that looks like a key to an MCP tool.
- `SG-STOP-DB-WIPE` — MongoDB `dropDatabase`, Redis `FLUSHALL` and `FLUSHDB`.
- `SG-STOP-GIT-DESTRUCTIVE` — deleting remote branches, tags or the main branch, rewriting history, and `git reset --hard` on a shared or unknown branch.
- `SG-STOP-REPO-DELETE` — deleting a whole repository, Vercel project or Supabase project.
- `SG-STOP-PUBLISH` — publishing packages and images.
- `SG-STOP-CLOUD-DELETE` — deleting cloud environments and data.
- `SG-STOP-LOCAL-WIPE` — `git clean` with ignored files, `docker system prune` with volumes.
- `SG-STOP-PC-WEAKEN` — loosening the execution policy, turning Defender off, `chmod -R 777`, writing to `authorized_keys`.
- `SG-STOP-PC-SYSTEM` — deleting registry keys, shutting down or restarting the PC.

### Extended

- **Rules** — updates without a condition, more forms of download-and-run, home deletion and production deploy, including MCP tools with the same effect.
- **Rule order** — rules that cannot be approved are evaluated first, so approving one operation no longer lets a home deletion in the same command line through.
- **Approvals for file writes** — now bound to the file path and the replaced text as well as the new content.
- **Rule file** — optional `command_regex`, `keywords`, `mcp_pattern`, `mcp_command`, `file_pattern`, `shared_branch_pattern` and `fragments`. Existing custom files keep working but do not receive the new default rules.

On 963 synthetic cases, misses went from 266 in v0.4.0-preview to 0 and false positives from 15 to 0. The rules were tuned on these cases, so this does not establish real-world accuracy. Records: [first expansion](measurements/2026-12-19-stop-rule-expansion.md) · [second expansion](measurements/2026-12-19-stop-rule-expansion-2.md).

### Still not stopped

Confirmed by running the rules on each form:

- **Any rule** — operations inside a script file, and commands built from variables or base64.
- **SUMI Guard** — turning hooks off in `~/.codex/config.toml`, deleting a copy kept outside `~/.sumi`, stopping its process, extracting an archive over `~/.claude`, and breaking the settings file with an edit that does not mention hooks.
- **Git** — `push --mirror`, `branch -M old main`, `update-ref -d`, `reset --keep`, expiring the reflog.
- **Data** — SQL files run with `psql -f`, updates with `WHERE true`, wipes from a library such as Python's, dropping a MongoDB collection.
- **PC** — adding Defender exclusions, turning the firewall off, `chmod -R 666`.
- **Keys** — archiving or copying a whole folder that contains them, `cat server.key > x.txt`, `scp`, `aws s3 cp`.

An input of about 56,000 characters that contains many rule keywords can exceed the time limit and be stopped even when it is harmless.

Not yet verified: installation and STOP behavior on Windows, the new rules in real Claude Code and Codex sessions, and the 24 tests excluded from the Linux release check.

## [0.4.0-preview] - 2026-12-19

- **Inventory (S1)** — read-only inspection of Claude Code and Codex settings, separate from runtime enforcement. [Windows fixtures](measurements/2026-12-05-s1-defense-inventory.md).
- **STOP (S2–S5)** — shared action format, rule-based pre-tool denial, expiring one-use approvals tied to content, secret checks on writes, and local decision/human events. [Design](docs/51-stop-pipeline.md) · Denials confirmed on all three routes (shell, file write, MCP) with both agents in Linux containers: [Codex](measurements/2026-12-18-s2-codex-stop-docker.md) · [Claude Code](measurements/2026-12-19-claude-code-stop-docker.md).
- **Rules** — zero misses and false positives on 455 tuning fixtures. [Limitations](measurements/2026-12-18-stop-rule-precision.md) include complex shell and SQL inputs. This result does not establish real-world accuracy.
- **Product and support** — [scope](docs/70-scope.md), Japanese onboarding, per-rule stop messages, configuration backups, removal, doctor, [troubleshooting](docs/61-troubleshooting.md), [privacy](docs/80-privacy.md) and issue templates.
- **Distribution** — versioned ZIP, SHA-256 manifest, Authenticode signing workflow and explicit update checks. [Release guide](docs/90-release.md). This preview is unsigned; the install command pins the SHA-256 of the ZIP.
- **Upgrade note** — the new installer registers STOP hooks for detected standard profiles. Existing Lite and MONITOR setups are not automatically migrated. Review hooks and permissions before use. The inventory CLI is available in the source tree.

Not yet verified: installation and STOP behavior on Windows, and the 24 tests excluded from the Linux release check, including the ClaudeMonitorHookProfile test that previously hung on Windows.

## [0.3.0-preview] - 2026-12-05

Readable records and a pre-commit secret check. Assessment records can now be
listed and explained in Japanese (`SumiGuardLite.ps1 History`), a self-test
checks the registered guards in one command, and the Secret Scanner can stop a
commit that carries a key. The default is still MONITOR; nothing here
registers the enforcement hook or the pre-commit hook for you.

### Added

- **Lite `History`** (`tools/Show-SumiGuardHistory.ps1`, called by `tools/SumiGuardLite.ps1 History`): reads the assessment store only (through `Get-SumiGuardAssessmentRecord` without an ID) and prints one Japan day newest first (`-Date`, `-Status`, `-Limit` 1-200, default 20) or one record's reasons and check points (`-Id`) from `SumiGuard.AssessmentHistory`; empty, no match, not found and read failures each end with their own fixed code. Its Japanese texts are a new `history` section of the AssessmentExplanation `ja-JP.json`, which that module now validates. CI: `tests/Invoke-SumiGuardHistoryToolTests.ps1`. ([docs/44](docs/44-lite.md), [measurement](measurements/2026-12-04-lite-history.md))
- **Git pre-commit guard, Phase 2 of issue #1** (`SumiGuard.GitHookSetup`,
  `tools/Invoke-SumiGuardGitHookSetup.ps1`): `-Action Install|Status|Uninstall`
  with a required `-RepositoryPath` puts one `#!/bin/sh` pre-commit hook (LF,
  no BOM) into the hooks directory Git actually uses (`git rev-parse
  --git-path hooks`, so `core.hooksPath` is followed, never changed). The hook
  runs the Secret Scanner with `-NoProfile -NonInteractive` and no
  `-ExecutionPolicy`, passes `GIT_INDEX_FILE` through, and lets a commit
  through only on exit 0 together with the scanner's PASS line; BLOCK, ERROR,
  a missing scanner or PowerShell, a policy refusal or any other result stops
  it. Ownership is by exact content (the hook is regenerated from its own
  paths), not by a marker: a foreign hook is CONFLICT, an edited one MODIFIED,
  and neither is overwritten or removed; a hook whose scanner moved is
  BROKEN. Hooks shared with other worktrees or outside the repository need
  `-AcceptSharedHooks`; a user/system `core.hooksPath` or a linked hooks
  directory is always refused. Writes go through a temporary file that is read
  back first. `git commit --no-verify` still bypasses it.
  ([docs/48](docs/48-git-pre-commit-guard.md))
- **CI**: `tests/Invoke-GitHookSetupTests.ps1` (real `git commit` runs in
  disposable repositories, including `-a`, `<path>`, `--amend`, partial
  staging, the initial commit, worktrees, `core.hooksPath`, a junction and
  Japanese paths with spaces).
- **Secret Scanner, Phase 1** (`SumiGuard.SecretScanner`,
  `tools/Invoke-SumiGuardSecretScanner.ps1`; GitLab issue #1): scans what the
  next commit would record (the Git index, not the working tree) for OpenAI,
  Anthropic, Hugging Face, Supabase service_role / secret, Stripe, GitLab and
  GitHub keys, private keys, `.env` files and secret values in env-style files
  (`.env.example` included). Publishable keys and the Supabase anon key are
  not reported. Exit 0 = PASS, 1 = BLOCK, 2 = ERROR; anything it could not
  read (git failure, broken HEAD, missing blob, unmerged entry, file over
  `-MaxFileBytes`) is ERROR, never PASS. Reports file, line, rule ID and kind
  only, never a matched value. No external tool; not registered as a hook
  anywhere yet. ([docs/47](docs/47-secret-scanner.md))
- **CI**: `tests/Invoke-SecretScannerTests.ps1` (disposable repositories and
  secret-shaped values assembled at run time; the operator's Git configuration
  is not read).
- **Assessment history** (`SumiGuard.AssessmentHistory`): lists a supplied
  full-read snapshot by UTC instant descending and ordinal ID ascending, with
  status, origin and inclusive UTC range filters, a bounded result count and
  Japanese details. Distinguishes empty, no match and read failure; validates
  all records before filtering and rejects duplicate IDs. Reuses the existing
  explanation and view contracts, with no store access or UI integration.
  ([contract](docs/assessment-history.md),
  [measurement](measurements/2026-11-29-assessment-history.md))
- **Japanese assessment explanations** (`SumiGuard.AssessmentExplanation`):
  adds fixed Japanese labels, explanations and review points for the four
  assessment states, three rules and eight assessment reasons. Reuses the
  AssessmentView validator, keeps partial assessments visible, and preserves
  the distinction from authorization, approval, execution and authenticity.
  Loads its bundled text as explicit UTF-8 and returns fixed failures for
  missing dependencies or text resources. No input text interpolation or AI API.
  ([contract](docs/assessment-explanation.md),
  [measurement](measurements/2026-11-29-assessment-explanation.md))
- **Assessment display projection** (`SumiGuard.AssessmentView`): converts one
  supported metadata-only assessment into a separate display object. Preserves
  assessment states and keeps policy, approval, execution and authenticity
  unestablished. Rejects unknown shapes and values without echoing input, and
  does not read stores, register hooks or execute actions. Includes synthetic
  tests registered in the existing CI runner. ([contract](docs/assessment-view.md),
  [measurement](measurements/2026-11-29-assessment-view.md))
- **Self-test** (`tools/Invoke-SumiGuardSelfTest.ps1`, `SumiGuardLite.ps1 SelfTest`,
  `SumiGuard.SelfTest`): checks in one command whether the guards still work
  after a Claude Code update or a settings change. It feeds fixed PreToolUse
  events to the hooks registered in `~\.claude\settings.json` (Bash, PowerShell
  and `mcp__claude_ai_Supabase__execute_sql`; "should stop" and "should pass"
  cases together, and a run where everything stops fails), runs a registered
  SUMI Guard MONITOR hook against throw-away stores, reads the settings without
  changing them (`defaultMode`, `disable*` placement, matchers, hook files) and
  records the `claude --version` and PowerShell versions. Hooks that are not
  registered are named and counted neither way. Claude Code's own permission
  matching and guard-sql's DDL approval are not measured and are listed as
  unverified on every run. Calls no model. Exit 0 only when every counted item
  passed; 1 on any failure or when no hook could be run.
  ([docs/46](docs/46-selftest.md))
- **CI**: `tests/Invoke-SumiGuardSelfTestTests.ps1` (fixture `.cmd` hooks and
  settings samples under `tests/fixtures/selftest`; the real `~\.claude` is not used).
- **PowerShell tool route** (`-TrustedPowerShellToolRoute` on the MONITOR
  hook, `-AssertPowerShellToolRoute` on the setup tool): commands from Claude
  Code's PowerShell tool are assessed as PowerShell language with the version
  left unclaimed (interpreter kind `POWERSHELL_LANGUAGE`, store scope
  `POWERSHELL_COMMAND_V1`), instead of being recorded as UNASSESSABLE. Found
  in the 2026-11-08 real-machine check: that tool ran pwsh 7, so
  `-TrustedWindowsPowerShellRoute` would have been a false claim. Refused for
  `Bash` and when combined with the Windows PowerShell assertion. Lite always
  states this route and `Status` reports old registrations; running `Install`
  again updates them. ([docs/45](docs/45-powershell-tool-route.md))
- **Daily report**: the "could not be checked" count is broken down by reason
  in plain Japanese.

- **SUMI Guard Lite** (`tools/SumiGuardLite.ps1`): one entry point for the
  MONITOR hook only — `Install` (creates the stores if missing, then registers
  the hook), `Status` (reads only), `Report` (daily report) and `Uninstall`
  (records kept). `-Scope User|Project` is required, so the settings file is
  still chosen every time. Stores default to `%LOCALAPPDATA%\SumiGuard\lite-stores`,
  outside any project. Settings are changed only through
  `Invoke-SumiGuardClaudeMonitorHookSetup.ps1`; Lite never registers the
  enforcement hook and never deletes a record. ([docs/44](docs/44-lite.md))
- **CI**: `tests/Invoke-SumiGuardLiteTests.ps1` (synthetic settings and
  marker-only stores; real store creation is not exercised in CI).
- **Daily report** (`SumiGuard.DailyReport`, `tools/Show-SumiGuardDailyReport.ps1`):
  one local day of assessment records in plain Japanese for readers who are not
  engineers (how many AI commands were checked, which needed attention, which
  could not be checked, and what the report cannot tell). Test records are
  counted apart; unknown or malformed records are counted, never guessed into a
  status. Read-only on the store; `-OutputPath` writes BOM-free UTF-8 to a new
  file and refuses to overwrite. Carries no command text, because assessment
  records hold none. ([docs/43](docs/43-daily-report.md))
- **CI**: `tests/Invoke-DailyReportTests.ps1` (synthetic; the end-to-end case
  with a real AssessmentStore runs on Windows only).
- **Log integrity checkpoints** (`SumiGuard.LogIntegrity`,
  `tools/Invoke-SumiGuardLogCheckpoint.ps1`): the plain SHA-256 of an NDJSON
  log up to its last complete line, and a check that the log still starts with
  those bytes (`INTACT` / `MODIFIED` / `TRUNCATED`). Covers events,
  failures, retention and assessments. Read-only, takes no store lock, returns no
  content or path. Unkeyed: it shows tampering only when the checkpoint is kept
  outside the store, and the tool refuses to write it inside.
  ([docs/41](docs/41-log-integrity-checkpoint.md))
- **CI**: `tests/Invoke-LogIntegrityTests.ps1` (synthetic, DPAPI-independent).
- **Enforcement demo** `demo/Start-SumiGuardEnforcementDemo.ps1`: six scenes
  (off, recorded, denied, unlisted tool, kill switch, kill switch removed)
  against the real enforcement hook, fed through standard input without
  calling Claude. Disposable `%TEMP%` folder only; optional asciicast output
  for the README GIF. Host behaviour on deny is backed by the gate 2 and 4
  records, not by the demo.
- **CI**: `tests/Invoke-EnforcementDemoSyntheticTests.ps1` runs the demo with
  the hook's test seam in place of the DPAPI store and checks every scene,
  the cast file, cleanup, and that no path or user name is printed.
- **Claude Code MONITOR hook setup** (`tools/Invoke-SumiGuardClaudeMonitorHookSetup.ps1`,
  `SumiGuard.HookSetup`): `-Action Install` registers the MONITOR hook for the
  PowerShell tool in one named settings file, using the registration verified
  in docs/28; `-Action Uninstall` removes only that entry. Everything else in
  the file is checked to be unchanged before writing, a second Install is a
  no-op, a changed file is backed up beside itself, written through a
  temporary file and read back. `-WhatIf` writes nothing. Registers the
  MONITOR hook only, never the enforcement hook, and never deletes a store.
  Runs only when the operator invokes it with the required `-Action` and
  `-SettingsPath` (no default settings file); no hook, demo or other tool
  calls it, only its own test.
  ([docs/42](docs/42-claude-monitor-hook-setup.md))
- **CI**: `tests/Invoke-ClaudeMonitorHookSetupTests.ps1` (synthetic settings
  and stand-in stores, DPAPI-independent).

### Changed

- Lite no longer says Claude Code must be restarted: in the real-machine check
  the hook recorded from the same session.
- `.gitignore`: `.claude/settings.local.json` and `*.sumi-guard-backup-*`.
- Repository moved to GitLab (`shingokumon-group/sumi-guard`); README and
  SECURITY links point there.

### Fixed

- `tests/Invoke-AssessmentHistoryTests.ps1`: the extended-getter case skips
  the `Count` override on Windows PowerShell 5.1, where it cannot be set, and
  checks the same path through `Length`. The module was unchanged.

### Measured

| What | Result | Record |
|---|---|---|
| Merged master (!6, !7, !8, !11), Windows PowerShell 5.1.26100 | Syntax 123/123, test suite 35/35, analyzer Error 0 | [2026-12-04](measurements/2026-12-04-windows-verification.md) |
| Lite `History` on the operator's real store, read only | LISTED, store files unchanged (SHA-256) | [2026-12-04](measurements/2026-12-04-lite-history.md) |

### Not included

- PowerShell 7: 13 existing test files fail there (store creation, cause A);
  CI and the registered MONITOR hook use Windows PowerShell 5.1.
- The pre-commit hook has not been installed on a working repository yet;
  its tests use disposable repositories.
- `History -Id` and `-Status` were run on synthetic stores only.
- Codex enforcement, and routes other than `tool_input.command`.

## [0.2.0-preview] - 2026-10-28

Opt-in `ENFORCE_RECORDING` ("do not run what cannot be recorded") for one
Claude Code route, with all four safety gates closed by measurement. The
default is still MONITOR, and nothing registers the enforcement hook for you.

### Added

- **Recording decision and Claude deny response** (`SumiGuard.EnforcementDecision`,
  `SumiGuard.ClaudeResponse`): pure functions that turn a recording result into
  ALLOW / DENY with a fixed reason code, and a DENY into the fixed Claude Code
  `PreToolUse` deny JSON. No command text, path or exception text can reach
  the response. ([docs/33](docs/33-recording-enforcement-decision-stage.md),
  [docs/34](docs/34-claude-pretooluse-response-prototype.md))
- **Operator setting and kill switch** (`SumiGuard.EnforcementControl`):
  `enforcement.json` in a control directory restricted to the user and SYSTEM;
  creating `ENFORCEMENT_OFF` there returns to MONITOR on the next call; any
  doubt about the setting also means MONITOR.
  ([docs/36](docs/36-gate4-enforcement-control.md))
- **Bounded lock wait and narrower reasons**: `LOCK_TIMEOUT` and
  `STORE_CAPACITY_REACHED` are reported separately from other body-store failures.
- **Notice file**: one fixed-field line per deny or fail-open, separate from
  the recording stores, size-capped, with an action hint
  (`RUN_RETENTION_CLEANUP`, `RETRY_LATER`, `CHECK_STORE_ACL`).
- **Opt-in enforcement hook** `hooks/Invoke-SumiGuardEnforcementHook.ps1`:
  steps aside unless the operator enforces this exact route; records the
  encrypted body; denies when the recording is not confirmed; fails open with
  a notice on unreadable input or its own failure.
  ([docs/37](docs/37-gate4-enforcement-hook.md))
- **Operator check tools** `tools/Invoke-SumiGuardGate3OperatorCheck.ps1` and
  `tools/Invoke-SumiGuardGate4OperatorCheck.ps1`, writing redacted result files.
- **README safety-gate table** with the record behind each gate.

### Measured

| Gate | Result | Record |
|---|---|---|
| 2. Host honours deny | PASS, Claude Code 2.1.309 | [2026-10-23](measurements/2026-10-23-claude-pretooluse-deny-gate2.md) |
| 3. DPAPI and ACL on the operator machine | PASS, 31/31 cases | [2026-10-27](measurements/2026-10-27-gate3-operator-check.md) |
| 4. Enforcement hook on one route, kill switch | PASS, Claude Code 2.1.310, Bash | [2026-10-28](measurements/2026-10-28-gate4-operator-check.md) |

### Fixed

- Hook tests now send standard input as exact bytes; Windows PowerShell 5.1
  could prepend a BOM. (#16)
- Under strict mode in Windows PowerShell 5.1, listing the properties of an
  empty object threw; the hook, control, decision and response modules no
  longer do this.

### CI

- Failing test cases are also written as workflow annotations, so a failure
  can be named without downloading the job log.

### Not included

- Codex enforcement (gate 2 was measured on Claude Code only).
- Routes other than tools with a `tool_input.command` string.
- Automatic hook registration; enabling enforcement for daily use stays a
  manual operator decision.

## [0.1.0-preview] - 2026-10-20

First public preview: MONITOR-only local audit of Claude Code and Codex
`PreToolUse` events on Windows, metadata-only by default, with DPAPI-protected
body storage on explicit opt-in, read-only CLI, and Windows PowerShell 5.1 CI.

[0.3.0-preview]: https://gitlab.com/shingokumon-group/sumi-guard/-/compare/v0.2.0-preview...v0.3.0-preview
[0.2.0-preview]: https://gitlab.com/shingokumon-group/sumi-guard/-/compare/v0.1.0-preview...v0.2.0-preview
[0.1.0-preview]: https://gitlab.com/shingokumon-group/sumi-guard/-/tags/v0.1.0-preview
