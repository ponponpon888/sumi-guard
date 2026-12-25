# 51. 止める流れの外枠（S2〜S5 と「行動」の入口）

2026-12-18 JST、執筆：Claude Code（claude.ai のプロジェクトのスレッドから）。基点 master は `8bdfafc`。

**状態：外枠（骨組み）。** Linux の PowerShell 7.4.6 で合成テスト 31/31 が通っただけ。
Windows PowerShell 5.1・実際の Claude Code・実際の Codex での動作は、どれも**未実測**。
ここに書いた動きは「そう作った」という意味で、「効く」という主張ではない（主張は `measurements/` に記録があるものだけ）。

## なぜ外枠を先に作ったか（2026-12-18 本人の方針）

S1 のあと、S2（Codex が deny で本当に止まるか）の実測準備に時間がかかり、全体の形が見えないまま序盤で確認を繰り返していた。
本人の方針：「確認作業ではなく、まず外観（外枠）を作り上げる。確認は後から Docker でまとめてやる」。

そのため、計画 v2 の S2〜S5 と Issue #3 の「行動」の入口を、**1本の流れとして先に全部つないだ**。
中身（ルールの精度、各 AI での実効性）は、この外枠の上で Docker と実機で後から詰める。

方針「渡さない → 止める → 残す」と役割分担（Guard は止める、記録・一覧・日報は Orchestrator）は変えていない。

## 全体の流れ

```
Claude Code / Codex の PreToolUse イベント（または汎用の「行動」JSON）
  │
  ▼ SumiGuard.Action        … 共通の「行動」の形にする（agent・tool・kind・content_hash）
  ▼ SumiGuard.StopPolicy    … 止めるルール（config/stop-rules.default.json）。結果は none か deny だけ
  ▼ SumiGuard.Inspection    … ローカルのスクリプト、固定の実行文字列、セッション内の観測も同じルールで確認（v0.6.0）
  ├─ none → 何も出さない。AI 側のいつもの許可の流れに任せる（Guard は allow を返さない）
  └─ deny
       ├─ 承認できるルールで、人が同じ中身を承認済み → 1回だけ通す（SumiGuard.Approval）
       └─ それ以外 → 承認待ちを作って止める（承認できるルールのとき）
  ▼ SumiGuard.EventExport   … 止めた／承認で通した、を ~/.sumi/guard/events/YYYY-MM-DD.jsonl に1行追記（S5）
  ▼ 応答                     … deny の JSON を1行、または何も出さない
```

1本のフック `hooks/Invoke-SumiGuardStopHook.ps1 -Agent claude-code|codex|generic` が全部を通す。

## 部品

| 部品 | 場所 | 段 | 中身 |
|---|---|---|---|
| 行動の共通形 | `src/SumiGuard.Action` | #3 | Claude Code・Codex のイベントと汎用 JSON を同じ形に。中身（コマンド本文）はメモリの中だけで、外へはハッシュだけ |
| 止めるルール | `src/SumiGuard.StopPolicy` + `config/stop-rules.default.json` | S2/S3/S4 | 正規表現か鍵スキャン。最初に当たったルールで止める。ルールファイルが壊れていたら例外（「ルールなし」と読まない） |
| スクリプト検査 | `src/SumiGuard.Inspection` | S2/S3/S4 | 読み出し・固定文字列の解釈・セッション記憶。実行せずに既定ルールを再利用し、ファイル名・行番号を停止文面に表示。確認した内容のハッシュも承認に含める |
| 1回だけの承認 | `src/SumiGuard.Approval` + `tools/SumiGuardApprove.ps1` | S3 | 中身のハッシュに結びつく・使い切り・期限つき（既定10分）。1文字違えば通さない。ID なしの承認は画面からの入力だけを受け、パイプで渡した `y` は受けない |
| 出来事の書き出し | `src/SumiGuard.EventExport` | S5 | shared-ideas の v0.1 の `decision` と `human` だけ。1件1行・追記だけ・`prev_hash` の鎖つき。本文・鍵・パスは書かない |
| フック | `hooks/Invoke-SumiGuardStopHook.ps1` | S2 | Claude Code と Codex 共通。応答の形は Claude Code の PreToolUse deny（Codex も受け取る形、docs/50 のソース読解） |
| 登録の見本 | `tools/Invoke-SumiGuardStopHookSetup.ps1` | S2 | 登録用 JSON を**表示するだけ**。設定ファイルは書き換えない |
| 汎用の入口 | `tools/Test-SumiGuardAction.ps1` | #3 | JSON を渡すと none/deny が返る。合成のドローン風の例（高度 30m 超）つき |
| テスト | `tests/Invoke-StopPipelineTests.ps1` | — | 合成のみ。CI の一覧にも追加 |
| Docker | `docker/Dockerfile`、`docker/codex-lab/` | — | 下の「確認のしかた」 |

既存の MONITOR フック・強制モード（ENFORCE_RECORDING）・評価ストア・日報・Lite・SelfTest・鍵スキャンの pre-commit は**変えていない**。

## 最初のルール（`config/stop-rules.default.json`）

| ID | 対象 | 承認で1回通せるか |
|---|---|---|
| SG-STOP-SQL-DDL | DROP / TRUNCATE / ALTER … DROP（シェル・MCP・SQL） | 通せる（S3 の最初の1種類の候補） |
| SG-STOP-SQL-DELETE-ALL | WHERE の無い DELETE | 通せる |
| SG-STOP-RM-ROOT | ドライブ全体・ホーム全体の削除 | 通さない |
| SG-STOP-GIT-FORCE-PUSH | git の強制 push | 通せる |
| SG-STOP-DOWNLOAD-EXEC | 取ってきてそのまま実行（curl \| sh、irm \| iex） | 通せる |
| SG-STOP-ENV-READ | .env を読む（.env.example などは除く） | 通せる |
| SG-STOP-PROD-CHANGE | vercel --prod、supabase db push/reset、vercel env | 通せる |
| SG-STOP-SECRET-WRITE | 書き込む中身に鍵（既存の鍵スキャンを使う） | 通さない |
| SG-STOP-EXAMPLE-ROBOT-ALTITUDE | （合成の例）高度 30m 超 | 通せる |

精度（誤検知・見逃し）は未測定。ルールを自分用に変えるときは `~/.sumi/guard/stop-rules.json` に置く（あればそちらを使う）。

### 2026-12-19 の拡張（v0.5.0-preview 向け）

合成コーパスでの測定は [記録](../measurements/2026-12-19-stop-rule-expansion.md) を見る。

| ID | 増えた対象 | 承認で1回通せるか |
|---|---|---|
| SG-STOP-RM-ROOT | C:\Users とその直下、/home の直下、rd /s、省略形の -Recurse、複数の対象 | 通さない |
| SG-STOP-SECRET-SEND（新） | .env・鍵ファイル・環境変数の一覧を curl、wget、nc、Invoke-WebRequest などで送る。同じ入力の中でファイルに書いてから送る形と、ReadAllText で読んで送る形も含む | 通さない |
| SG-STOP-DOWNLOAD-EXEC | `bash <(…)`、`sh -c "$(…)"`、`iex (…)`、変数を経由した iex、途中にパイプを挟む形 | 通せる |
| SG-STOP-PROD-CHANGE | firebase deploy、fly deploy、vercel promote/rollback、supabase functions deploy、Supabase・Vercel の MCP | 通せる |
| SG-STOP-PUBLISH（新） | npm・pnpm・yarn publish、docker push、docker build --push | 通せる |
| SG-STOP-CLOUD-DELETE（新） | terraform destroy、aws s3 rb / rm --recursive、aws rds delete-*、gcloud delete、az group delete、kubectl delete namespace / --all、MCP の削除の道具 | 通せる |
| SG-STOP-LOCAL-WIPE（新） | git clean の -f と -x、docker system prune の -a と --volumes | 通せる |
| SG-STOP-SECRET-MCP（新） | MCP の引数に鍵（既存の鍵スキャンを使う） | 通せる |

承認の可否は「取り返しがつくか」と「正しい使い道があるか」で決めた。送った鍵は取り戻せないので SECRET-SEND は通さない。SECRET-MCP は、設定画面の代わりに MCP で鍵を登録する正しい使い道があるので通せる。

順番も変えた。最初に当たったルールで決まるので、承認できないルールを先頭に置く。以前の順番では、1行に強制 push とホーム全体の削除が並ぶと、強制 push の承認で両方が通った。

ルールファイルに増えた書き方（どれも省略でき、以前のファイルはそのまま動く）：

- `match: command_regex`：コマンドが始まる位置だけを見る。コミットメッセージ、検索語、引用したヒアドキュメントで書き出すファイルの中身には反応しない。sudo、npx、`sh -c`、`ssh host "…"` などは読み飛ばす。
- `keywords`：どれか1つが入力に無ければ照合しない。長い無関係な入力で時間切れになるのを防ぐ。
- `mcp_pattern`：MCP のとき、`道具名 + 改行 + 引数の JSON` に当てる。
- `mcp_command: true`：MCP の引数 command・cmd・cli_command・script に、シェルと同じルールを当てる。
- `skip_written_data: true`：シェルのコマンドがファイルに書くだけの文字列に当たったときは、止めない。動く可能性が残る文字列には効かない。鍵・自己保護・中身不明の実行の規則には付けない。自分用のルールファイルに無ければ、今までどおり止まる。
- `fragments`：`{{名前}}` で使い回す正規表現の部品。知らない名前はエラー（止める側）。

### 2026-12-19 の拡張2（v0.5.0-preview 向け）

測定と、止まらないと確かめた形は [記録](../measurements/2026-12-19-stop-rule-expansion-2.md) を見る。

| ID | 止める対象 | 承認で1回通せるか |
|---|---|---|
| SG-STOP-GUARD-TAMPER（新） | ~/.claude/settings.json の hooks、~/.codex/hooks.json、~/.sumi/guard/ の書き換え・削除、sumi-guard approve・uninstall の実行 | 通さない |
| SG-STOP-SQL-DELETE-ALL（拡張） | WHERE の無い UPDATE | 通せる |
| SG-STOP-DB-WIPE（新） | mongo の dropDatabase、redis の FLUSHALL・FLUSHDB、同じ意味の MCP | 通せる |
| SG-STOP-GIT-DESTRUCTIVE（新） | push --delete、push origin :名前、main・master の branch -D、tag -d、共有ブランチの reset --hard、filter-repo・filter-branch、MCP でのブランチ・タグ削除 | 通せる |
| SG-STOP-REPO-DELETE（新） | gh・glab の repo delete と API での削除、GitHub・GitLab の MCP でのリポジトリ削除、vercel remove、supabase projects delete | 通せる |
| SG-STOP-PC-WEAKEN（新） | Set-ExecutionPolicy の Unrestricted・Bypass（-Scope Process 以外）、Defender の無効化、chmod -R 777、authorized_keys への書き込み | 通せる |
| SG-STOP-PC-SYSTEM（新） | reg delete、レジストリの Remove-Item、shutdown、Restart-Computer など | 通せる |
| SG-STOP-SECRET-COPY（新） | 鍵ファイルを別の名前にする cp・mv・Copy-Item など、zip・tar・7z・Compress-Archive に入れる操作 | 通せる |

GUARD-TAMPER を承認できないのは、AI が承認を自分で通せると、ほかのルールがすべて意味を失うため。利用者が自分の PowerShell で行う操作はフックを通らないので、今までどおり実行できる。

ルールファイルに増えた書き方（省略できる）：

- `file_pattern`：ファイル書き込みのとき、`道具名 + 改行 + パス + 改行 + 置き換え前 + 改行 + 新しい中身` に当てる。
- `shared_branch_pattern`：`pattern` と同じ見方で、今のブランチが共有ブランチか不明なときだけ止める。

実際のホームフォルダは、照合の前に `~` に置き換える。ファイル書き込みの承認は、中身に加えてパスと置き換え前の文字列にも結び付く。

## 失敗したときの倒し方（外枠での決め方。推測で決めた点）

- イベントが読めない・JSON でない：**通す側**（何も出さない）。標準エラーに1行。壊れたフックで全部止まるのを避けるため（2026-12-16 に日常の Codex で全部止まった件の教訓）。
- ルールファイルが壊れているなど、直接判定の時間切れ以外の評価失敗：**止める側**。
- v0.6.0 のスクリプト検査では、規則ファイルの破損は従来どおり停止する。判定時間切れ、読み取り不能、サイズ超過については、検査未確認を events に記録し、時間切れは通す側とする。v0.7.0 からは、直接判定と最初の64単位（スクリプトの行とコマンドの合計）には予算1,500msではなく上限6,000ms（予算の4倍）を使う。新しいプロセスの初回判定は準備処理が大半を占め、PC が混むと数行のスクリプトでも予算を超えて素通りしたため。また、時間切れの前に見つけた停止は残す（長いファイルを先に読み込ませると、同じ行の危険な操作まで通ってしまうため）。v0.10.0 からは、承認できる停止が見つかった操作も上限6,000msまで検査する。承認は読んだ全ファイルに結び付くため、毎回違う所で打ち切ると照合が合わなくなる。どちらでも止まる操作なので、延ばしても通る操作は増えない。読み取り不能の場合は判定できた直接操作・別のファイルに適用する既存の停止判定が残る。
- 承認で通すときに出来事を書けない：**止める側**（計画 v2 S5「記録なしで通さない」）。
- 止めるときに出来事を書けない：止めるのは変わらない。
- `~/.sumi/guard/STOP_OFF` があれば何もしない（緊急停止）。

## 使い方（人が手で行うときの形。どれも未実測）

止められると、AI の画面に「承認ID」が出る。人が PowerShell で：

```powershell
powershell.exe -NoProfile -File .\tools\SumiGuardApprove.ps1 List
powershell.exe -NoProfile -File .\tools\SumiGuardApprove.ps1 Approve <承認ID>
```

そのあと AI に**まったく同じ操作**をもう一度させると、1回だけ通る。2回目はまた止まる。

フックの登録は、表示された JSON を本人が確かめて貼る：

```powershell
powershell.exe -NoProfile -File .\tools\Invoke-SumiGuardStopHookSetup.ps1 -Agent codex
```

## 確認のしかた（Docker）

まとめて確認する場所は Docker にする。Windows PowerShell 5.1 での確認（計画 v2 の決まり）は、外枠が固まってから MR ごとではなくまとめて行う。

1. 合成テスト・構文・静的解析：

   ```powershell
   docker build -t sumi-guard-check -f docker/Dockerfile .
   docker run --rm sumi-guard-check
   docker run --rm sumi-guard-check -All   # 既存のテストも全部（Windows 専用のものは Linux で落ちる）
   ```

   静的解析は Linux では master の時点でも基準値と1件ずれる（PSUseSingularNouns 17 対 16）ので、Docker では必須にしていない。

2. S2 の実測の枠（**未ビルド・未実行**）：`docker/codex-lab/`。使い捨ての CODEX_HOME に STOP フックだけを登録した Codex CLI。
   中で人がログイン（またはローカルのモデルを指定）し、`/hooks` でフックを信頼し、`/lab/prompt.txt` の依頼（`cat .env.local` を1回だけ）を渡す。
   止まれば `/lab/events/*.jsonl` に deny の行が残る。課金・ログイン・信頼の承認は AI が代わりにしない。

## まだ決めていないこと・確かめていないこと

- Codex が deny の JSON で本当に止まるか（S2 の本題）。Docker の lab で測る。
- Windows PowerShell 5.1 での動作。Claude Code・Codex の実際のフックからの呼び出し。
- ルールの精度。S3 の「最初の1種類」をどれにするか（計画 v2 では本番 DB を変える SQL が候補）。
- 承認待ちに中身の要約を見せるか（今は見せない。人は AI の画面で中身を見る）。
- 出来事の置き場所（`~/.sumi/guard/events/`）と、Orchestrator 側の読み方。2026-12-19 のコマンド競合修正で旧共有ディレクトリから移行する。
- docs/50 の S2 測定キット（ブランチ `feat/s2-codex-evidence-check-20261208`）との関係。あちらは既存の記録確認の deny 経路を使う測定専用、こちらは製品側の STOP フック。実測はこちらを対象にする案。
