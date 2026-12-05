# SUMI Guard の計画 v2：「止める」役に専念する（2026-12-05）

この文書は Issue #4 の残りを書き直した計画で、このリポジトリを開発する AI（Claude Code・Codex など）への指示書を兼ねる。作業を始める前に Issue #3（進化の方向）と一緒に読むこと。

- 関連: [Issue #3](https://gitlab.com/shingokumon-group/sumi-guard/-/work_items/3)・[Issue #4](https://gitlab.com/shingokumon-group/sumi-guard/-/work_items/4)
- 記録の受け口の計画（別リポジトリ）: `shingokumon-group/sumi-orchestrator` の `docs/plan-2026-12-05-agent-record-intake.md`

## 決まったこと（慧吾さん、2026-12-05）

1. Issue #4 の残りは「**渡さない → 止める → 残す**」の順で進める（7-B）。
2. Claude Code・Codex の記録を受け取る仕組みは **SUMI Orchestrator** に置く（7-C）。
3. **SUMI Guard は「止める」役に専念する。**

## 役割分担

| 段 | 中身 | 担当 |
|---|---|---|
| 渡さない | AI に渡す権限・鍵を最初から絞る | 人の設定作業。Guard は確かめるのを手伝うだけ |
| 止める | 危ない操作を実行の前に止める。人が承認したものだけ、1回通す | **SUMI Guard** |
| 残す | 誰が何をしようとして、誰が決めたかを残し、一覧・日報にする | **SUMI Orchestrator** |

Guard と Orchestrator のつなぎ目は1つだけにする：Guard が「止めた／人が承認した」出来事を共通の形で書き出し、Orchestrator がそれを読む（下の S5）。

## Guard でやること（止める）— この順に進める

各段は、着手するときに細かい指示書を別に作る。ここには「何を、どこまで」だけを書く。

### S1. 見張りの棚卸し（読み取りだけ）

- 今の自己テスト（`SumiGuardLite.ps1 SelfTest`）は Claude Code だけを見ている。これを広げ、**AI（Claude Code・Codex）ごとに、止めるフックが入っていて効いているか**を1コマンドで出す。
- 「渡さない」のうち PC で確かめられるもの（settings の deny、MCP の登録の有無）も並べて出す。
- 設定は読むだけ。書き換えない。PC（kuron・kumon）ごとに流す前提。

### S2. Codex に止めるフック

- Codex の実行前フックで「止める（deny）」を返し、**使い捨てのセッションで Codex が本当に止まるかを実測する**（v0.2 からの宿題）。
- Codex の実行前フックは「人に聞く（ask）」に対応していない（公開資料、未実測）。ask は使わず、S3 の形で人の確認を入れる。
- 中身が変わったフックは Codex の画面で承認し直すまで動かない（公開資料）。手順に書く。

### S3. 止めて、人が承認したら同じ操作を1回だけ通す

- 型は ai-workforce の guard-sql の DDL 承認と同じ：操作の中身のハッシュで承認し、**使い切り・期限つき**。中身が1文字でも違えば通さない。
- **まず1種類だけ**で始める。強制モード（v0.2）と同じく、安全ゲートを実測で閉じてから日常の設定にする。
- 承認の入口は手元のコマンド。スマホからの承認は、Orchestrator の画面ができてから別に考える。

### S4. 鍵スキャンを実際の作業リポジトリに

- !11 の pre-commit フックを、1つの作業リポジトリに入れ、入れる・外す・誤検知を実測する。鍵を Git に入れないことも「止める」の一部。
- worktree `C:\Dev\sumi-guard-secret-scanner-20261124` に残っている未コミットの4ファイルは、今の master から切った新しいブランチに移してから扱う。

### S5. 止めた・承認した出来事を、Orchestrator が読める形で書き出す

- 形は shared-ideas の [Guard の判定と記録の共通の形 v0.1](https://gitlab.com/shingokumon-group/shared-ideas/-/blob/main/notes/sumi-series/2026-11-24-guard-event-format.md) の `decision`（止めた・通した）と `human`（人が承認・却下した）だけ。1件＝1行、追記だけ。
- 鍵・パスワード・コマンドの本文・パスは書かない。中身はハッシュだけ。
- Guard は書き出すだけ。受け取って残す・一覧にする・日報にするのは Orchestrator。
- 書き出せなかったときは、その操作を通さない側に倒す（記録なしで通さない）。

## Guard でこれからやらないこと

- **記録・日報・一覧の新しい機能は足さない。** それは Orchestrator の仕事。
- 今ある見守りの機能（MONITOR フック・評価ストア・日報・Lite `History`）は**壊さず動かし続ける**。直すのは不具合と安全上の問題だけ。Orchestrator の受け口が実測で動いたあとで、移すか残すかを慧吾さんが決める。
- 今の Claude Code 向けの機能と主張は壊さない。主張は測定記録（`measurements/`）があるものだけ書く（変わらず）。

## 渡さない（人の設定作業。Guard のコードの外）

S1 より先に、または S1 と並んで慧吾さんが行う。AI は手順を用意し、設定の変更は本人の承認後に行う。

- claude.ai のコネクタの、道具ごとの許可の見直し（本番 DB の SQL・Vercel の環境変数と DNS・Stripe の書き込み・メール送信・GitLab のマージ）。
- PC 側の Supabase 接続を、プロジェクト限定・読み取り専用に。
- GitLab の鍵の検出。「パイプライン成功が必須」は、MR ごとに CI を走らせるリポジトリだけ。sumi-guard は CI を手動とリリースタグだけにしているので、今は付けない。

## 開発する AI への決まり（毎回）

- master に直接コミットしない。作業ブランチ→MR。
- Windows PowerShell 5.1 で、構文・テスト一式・静的解析（`.github/scripts/` の3本）を通してから MR を出し、完全な SHA と結果を MR に書く。
- 有料の AI API は呼ばない。`~\.claude` の設定とフックは、指示書で許されたとき以外は読むだけ。
- 推測で決めたこと・指示外に触れたことは、必ず報告に書く。

## この計画で推測で決めたこと（慧吾さんの確認待ち）

- S1〜S5 の順番。
- 今ある見守りの機能を「消さず、直すだけ」にすること。
- S3 の最初の1種類は、着手するときに決める（候補：本番 DB を変える SQL）。
- S5 の書き出し先は v0.1 の案のまま `~/.sumi/events/YYYY-MM-DD.jsonl`。Orchestrator 側と合わせて決める。
