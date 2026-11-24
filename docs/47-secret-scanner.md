# SUMI Guard Secret Scanner（コミット前の鍵スキャン）Phase 1

AI のコーディングエージェントが書いたコードや設定に API キーなどの秘密情報が混ざったまま、
Git にコミットされる事故を手前で止めるための検査器。対応する Issue は GitLab の #1。

既存の guard-secrets は「AI に `.env` を読ませない」読み取り側の防御で、
この Scanner は「コミットに秘密を入れない」書き出し側の防御。

> Phase 1 で作ったのは検査器本体だけで、どこにも登録していない。git の pre-commit / pre-push、
> Claude Code の PreToolUse には、まだつないでいない（下の「これからの段階」）。
> PASS は「対応ルールに一致するものが見つからなかった」という意味だけを持ち、安全の保証ではない。

## 使い方

```powershell
# いまのフォルダのリポジトリの、stage 済みの内容を検査する
.\tools\Invoke-SumiGuardSecretScanner.ps1

# リポジトリを指定する／JSON で受け取る
.\tools\Invoke-SumiGuardSecretScanner.ps1 -RepositoryPath C:\Dev\my-app
.\tools\Invoke-SumiGuardSecretScanner.ps1 -RepositoryPath C:\Dev\my-app -OutputFormat Json
```

- 終了コード: `0` = PASS（見つからなかった）、`1` = BLOCK（見つかった）、`2` = ERROR（検査を完了できなかった）。
- ERROR は PASS として扱わない。BLOCK と ERROR が同時に起きたときは ERROR を返し、見つかったものも一緒に出す。
- 引数: `-MaxFileBytes`（既定 10MiB。超えたファイルは ERROR）、`-GitPath`（既定 `git`）、`-GitTimeoutSeconds`（既定 60）。
- 外部ツールは使わない。PowerShell 5.1 / 7 と git だけで動き、ネットワークにも出ない。

## 方式の比較と採用理由

比べたのは次の3つ。

- A. PowerShell による自前実装
- B. Gitleaks との連携（Gitleaks を呼び出す）
- C. A と B の併用

### 比較

- **検知精度**
  - A: 今回の対象（下の「検知するもの」）に絞ったルールで、範囲は狭い。公開キーと秘密キーの区別（Supabase の JWT は
    payload の role を読む）は自前で作り込める。
  - B: ルールの数がはるかに多く、対象外のサービスの鍵も拾える。
  - C: B と同じ広さに、A の作り込みが加わる。
- **誤検知**
  - A: プレースホルダーの判定と公開キーの除外を、SUMI Guard の方針どおりに決められる。
  - B: 汎用のルール（generic-api-key など）があるぶん、誤検知も増えやすい。抑えるには `.gitleaks.toml`・`.gitleaksignore`・
    行内の `gitleaks:allow` を使う。これらは対象リポジトリの中に置けるので、AI が自分で書き足して検知を外せてしまう
    （`gitleaks git --help` の 8.30.1 の説明で確認。リポジトリの中の `.gitleaks.toml` は設定の読み込み順の4番目）。
  - C: 両方の誤検知が合わさる。
- **Windows 互換性**
  - A: Windows PowerShell 5.1 と PowerShell 7 で、同じ試験が通ることを確かめた（下の「確かめたこと」）。
  - B: 単体の実行ファイルで、Windows 版がある。手元には winget の 8.30.1 が入っていた。
  - C: 両方の条件を満たす必要がある。
- **外部依存関係**
  - A: なし（git だけ）。
  - B: Gitleaks の導入と更新が利用者ごとに要る。SUMI Guard からは自動で入れない方針。
  - C: B と同じ。入っていない端末では B の部分が動かない。
- **オフライン動作**
  - A: する。
  - B: 検査そのものはオフラインで動く（導入にはネットワークが要る）。
  - C: A と B と同じ。
- **保守性**
  - A: ルールを自分で保守する必要がある。新しい鍵の形式が出たら、ルールと試験を足す。
  - B: ルールの保守は上流に任せられる。その代わり、版が変わると挙動（終了コード、出力の形、サブコマンド名）が
    変わり得る。手元の 8.30.1 では stage の検査が `gitleaks git --staged` で、以前の `protect` とは名前が違う
    （どの版で変わったかは上流の変更履歴で確かめていない）。
  - C: 両方を保守する。
- **実行速度**
  - A: ファイル1つにつき git を1回起動する。数十ファイルなら数秒、数百ファイルでは数十秒かかり得る（未計測）。
  - B: 速い（Go 製、1プロセス）。
  - C: A と B の合計。
- **セキュリティ**
  - A: 鍵の値を出力・記録に出さないことを、コードと試験で固定できる。
  - B: 既定では見つけた値を出力に含める。`--redact` を毎回付ける必要があり、付け忘れると AI の会話に鍵が出る。
    `--max-target-megabytes` を超えたファイルは「飛ばす」で、検査できなかったものが PASS に紛れ得る。
  - C: B の注意点を、A の側で毎回守らせる必要がある。
- **ライセンス**
  - A: このリポジトリと同じ。
  - B: Gitleaks は MIT。同梱せず呼び出すだけなら、配布の条件は増えない。
  - C: B と同じ。

### 採用: A（PowerShell による自前実装）

- SUMI Guard の思想（依存を最小にし、ローカルで閉じ、検査できなかったものを安全扱いしない）にいちばん合う。
- 「値を絶対に表示しない」「上限を超えたものは ERROR」を、外部ツールの設定に頼らずに保証できる。
- 範囲が狭いことは限界として下に書く。Gitleaks の併用（C）は、Phase 2 以降の **任意の追加検査** として残す。
  その場合も、Gitleaks が無いことを理由に PASS にしない。値を伏せる設定を必ず付け、対象リポジトリの中の設定は読ませない
  （`--config` で明示する）。自動インストールはしない。

## 検査の仕様

### 何を検査するか

- 作業ツリーではなく、**次のコミットに入る内容（Git の index）**。`git diff-index --cached --raw -z -M` で、
  HEAD（初回コミットなら空の tree）との違いを取り、変わったファイルの **stage された blob の全体** を `git cat-file` で読む。
- 新規・変更・rename・copy・種類の変更: stage された内容を検査する。rename は新しいパスで報告する。
- 削除: 検査しない（削除するだけではコミットに秘密は入らない）。件数だけ数える。
- 部分的に stage したファイル（`git add -p`）: stage した部分の版だけを検査する。stage していない部分にある秘密は対象外。
- 初回コミット: 空の tree と比べる（SHA-1 と SHA-256 のリポジトリに対応）。
- `git commit <パス>` や `git commit -a` が使う一時的な index（`GIT_INDEX_FILE`）は、環境変数を引き継ぐので、
  そのコミットが使う index を検査する（試験で確認）。
- サブモジュール（gitlink）: 中身は検査しない（件数だけ数える）。サブモジュール側のリポジトリで検査する。
- シンボリックリンク: リンク先のパス文字列を検査する。

### 文字コードとファイル名

- git の出力はバイトのまま読み、ファイル名は UTF-8 として扱う（`core.quotepath=false`、`-z`）。日本語や空白を含む
  ファイル名を、そのまま報告する。表示では制御文字を `?` に置き換える（改行を含むファイル名で報告の行を偽造させない）。
- 内容は、UTF-8（BOM あり・なし）、UTF-16（BOM あり）として読む。先頭 8000 バイトに NUL を含むもの、
  または UTF-8 として読めないものは、バイト列のまま（Latin-1）で検査する。ルールはすべて ASCII なので、
  バイナリの中にそのまま入った鍵は見つかる。報告には「バイト列で検査」と付く。

### 検査できなかったとき（ERROR）

次の場合は ERROR（終了コード 2）で、PASS にしない。

- フォルダが無い、Git の作業ツリーではない、git が見つからない・起動できない・失敗した・時間切れ
- HEAD が壊れている（存在しないコミットを指す、など）
- stage の一覧を読めない、マージの衝突が未解決、想定外のファイル種別
- stage された内容を読めない（blob が無いなど）
- `-MaxFileBytes` を超えるファイル（読むのを途中でやめ、ERROR にする）
- 正規表現の時間切れ、その他の内部エラー（例外の種類だけを記録し、メッセージは出さない）

git の標準エラーは読み捨てる（パスや入力の一部を含むことがあるため）。

### 検知するもの

内容のルール（値のパターン）:

- `SG-SEC-001` OpenAI の API キー（`sk-proj-` などの project / service account / admin キーと、従来の形式）
- `SG-SEC-002` Anthropic の API キー（`sk-ant-api` などの形式）
- `SG-SEC-003` Hugging Face のトークン（`hf_`、`api_org_`）
- `SG-SEC-004` Supabase の service_role キー（JWT）。JWT の payload を復号し、`role` が `service_role` のものだけを
  検知する。`anon`・`authenticated` は公開キーなので検知しない。Supabase CLI のローカル開発用に公開されている見本の鍵
  （`iss` が `supabase-demo`）も検知しない
- `SG-SEC-005` Supabase の secret key（`sb_secret_`）。publishable key（`sb_publishable_`）は検知しない
- `SG-SEC-006` Stripe の秘密キー（`sk_live_` / `sk_test_` / `rk_` / webhook の `whsec_`）。publishable key（`pk_`）は検知しない。
  `sk_test_` もテストモードの秘密キーなので検知する
- `SG-SEC-007` GitLab のトークン（`glpat-` などの各種トークン、Runner 登録トークン）
- `SG-SEC-008` GitHub のトークン（`ghp_` などと `github_pat_`）
- `SG-SEC-009` 秘密鍵（PEM の `BEGIN ... PRIVATE KEY`。RSA・EC・DSA・OPENSSH・暗号化 PKCS#8 など）。
  見出しの行だけ（本体のない説明用の書き方）は検知しない
- `SG-SEC-011` env 形式のファイル（`.env`、`.env.*`、`*.env`）の中で、名前が SECRET・TOKEN・PASSWORD・API_KEY・
  SERVICE_ROLE・DATABASE_URL などで、値がプレースホルダーではない行。名前に PUBLIC・PUBLISHABLE・ANON を含むものは
  公開用として扱う

ファイル名のルール:

- `SG-SEC-010` `.env` と `.env.local`・`.env.production` などは、中身に関係なく止める。
  `.env.example`・`.env.sample`・`.env.template`・`.env.dist` は名前では止めないが、**中身は検査する**
  （`.env.example` に本物の値があれば BLOCK）
- `SG-SEC-012` 名前だけで秘密と分かるファイル: `id_rsa`・`id_ed25519` などの SSH 秘密鍵（`.pub` は対象外）、
  `*.key`・`*.p12`・`*.pfx`・`*.jks`・`*.keystore`、`service-account*.json`、`.git-credentials`・`.netrc`

### 誤検知対策の考え方

- 次のような値は、プレースホルダーとして検知しない: `example`・`placeholder`・`dummy`・`your`・`xxxx`・`changeme`・
  `replace`・`redacted`・`sample`・`insert`・`<…>`・`{{…}}`・`...`・`***` を含むもの、または文字の種類が8種類未満のもの
  （`sk_live_000…` など）。`$VAR`・`${VAR}`・`%VAR%` のような参照も検知しない。
- ドキュメントの中でも、条件は同じ。プレフィックスだけの説明（「`sk-ant-` で始まる」など）は、パターンの長さに
  届かないので一致しない。
- **ファイル名だけで全面的に許可はしない。** `.env.example` や docs の中にある本物の値も検知する。
- **行内の許可コメントや、鍵の値そのものを書いた allowlist は作らない。** 対象リポジトリの中に置く許可は、AI が自分で
  書き足して検知を外せてしまうため。誤検知がどうしても避けられないときの扱いは、Phase 2 以降で別に決める（未決）。

### 出力に出すもの・出さないもの

- 出すもの: ファイル名、行番号（ファイル名のルールは行番号なし）、ルールID、種類、対応方法、検査できなかった理由のコード、件数。
- 出さないもの: 見つけた値とその一部、行の中身、git の標準エラー、例外のメッセージ、リポジトリのフルパス。
- JSON には常に `"secret_values_included": false` を入れる。試験では、作った偽の鍵が出力のどこにも出ないことを確かめている。

## 漏れてしまったときの手順

1. **まず鍵を無効化する（ローテーション）。** 発行元（OpenAI・Anthropic・Hugging Face・Supabase・Stripe・GitLab・GitHub など）の
   管理画面で、その鍵を失効させて新しい鍵を発行する。公開リポジトリに一度 push した鍵は、履歴を消しても、
   第三者に拾われている前提で扱う。
2. 新しい鍵を、環境変数や秘密情報の管理機能（`vercel env`・`supabase secrets`・CI の変数など）に入れ直す。
3. 発行元のログで、漏れていた期間の不審な利用がないか確かめる。
4. そのあとで履歴から消す（`git filter-repo` など）。force push を伴うため、共同作業者と調整してから、本人の判断で行う。
   フォークやキャッシュには残り得る。
5. 再発防止として、この Scanner の結果と原因を記録する。

push する前（ローカルのコミットだけ）なら、`git reset --soft HEAD~1` で取り消し、値を消してからコミットし直す。
それでも、鍵がどこかに貼られた・送られた可能性があれば、無効化を先に行う。

## Git フックを迂回できる経路（Phase 2 以降でも残るもの）

この Scanner を pre-commit / pre-push につないでも、次の経路では動かない、または止められない。完全な漏えい防止は保証しない。

- `git commit --no-verify`、`git push --no-verify`（フックを飛ばす）
- `git -c core.hooksPath=…` や、フックのファイルの削除・書き換え（フックはリポジトリの中の設定で、AI も書き換えられる）
- フックを使わない Git クライアント、`git commit-tree` などの低レベルの操作
- `git rebase`・`git cherry-pick` など、pre-commit を通らないコミットの作り方
- GitLab / GitHub の Web 画面や API からの直接のコミット、別の端末や別のクローンからの push
- 値を分割・符号化（base64 など）・暗号化・圧縮（zip など）して書いたもの、Git LFS の実体
- すでにコミット・push 済みの履歴（pre-commit は新しく stage したものしか見ない。pre-push で送るコミットを見る設計にする）
- 対応ルールにない種類の鍵、ルールの形から外れた鍵

## これからの段階

- **Phase 1（今回）**: 設計と Scanner 本体。index の検査、CLI、試験、この文書。
- **Phase 2: git pre-commit。** この Scanner を pre-commit から呼び、PASS 以外でコミットを止める。
  登録は運用者が明示して行い、自動では入れない。→ 実装した（[docs/48](48-git-pre-commit-guard.md)、2026-11-24）。
- **Phase 3: git pre-push。** stage ではなく、**実際に送るコミット** を検査する。pre-push の標準入力の各行
  （ローカルの ref と SHA、リモートの ref と SHA）から、`<リモートの SHA>..<ローカルの SHA>`（新しいブランチなら
  `<ローカルの SHA> --not --remotes`）のコミットを `git rev-list` で並べ、各コミットの親との違い
  （`git diff-tree -r --raw -z -M --root`）に出てくる blob を検査する。削除の push は検査不要。
- **Phase 4: Claude Code の PreToolUse。** Bash / PowerShell のツールで `git commit` / `git push` を実行する前に検査し、
  BLOCK と ERROR で止める。`--no-verify` を付けた呼び出しも、ここでは止められる。
- **Phase 5: Codex など他の AI への対応。** SUMI Guard の既存のプロファイル（Codex の PreToolUse）に同じ判定をつなぐ。
- **Phase 6: SelfTest への統合と回帰試験。** 自己テストに次を足す（方針。まだ実装していない）。
  - 使い捨てのリポジトリに、実行時に作った偽の鍵を stage して「BLOCK になるはず」、安全なファイルで「PASS になるはず」の
    両方を流し、片方だけでは合格にしない（既存の自己テストと同じ数え方）。
  - pre-commit / pre-push に Scanner が登録されているか、登録先のファイルがあるかを読む（書き換えない）。
  - 本物のリポジトリや `~\.claude` は使わない。
- **Phase 7: ゼロトラストの整理（Issue #2）。** #2 の「出力の検査」の行に対応するのは、この Scanner のうちコミット時点の分だけ。
  AI の出力や会話の記録に鍵が出ることは、この Scanner では止められない（別の対策が要る）。

## 確かめたこと（2026-11-24）

`tests/Invoke-SecretScannerTests.ps1`（22項目。使い捨てのリポジトリと、実行時に作った偽の鍵だけを使う）を、
Windows PowerShell 5.1.26100 と PowerShell 7.6.10 の両方で流し、どちらも 22/22 合格だった。git は 2.52.0（Git for Windows）。

- ルールごとの検知（14 個の偽の値）、公開キー・プレースホルダー・本体のない PEM 見出しを検知しないこと
- 安全なファイルは PASS、stage した秘密は BLOCK で、ファイル名と行番号が正しいこと
- `.env.example` に本物の値があれば BLOCK、プレースホルダーだけなら PASS、`.env` は名前で BLOCK
- index と作業ツリーが違うとき（index だけに秘密がある／作業ツリーだけにある）、部分的な stage、rename・削除
- 日本語と空白を含むファイル名、初回コミット（秘密あり・なし・空）、複数の秘密、UTF-8 BOM・UTF-16・バイナリ
- 上限を超えるファイルは ERROR、BLOCK と ERROR が重なれば ERROR
- git の異常（作業ツリーでない、フォルダが無い、git が無い、失敗する git、壊れた index、壊れた HEAD、blob が無い、
  未解決の衝突）がすべて ERROR になり、PASS にならないこと
- `GIT_INDEX_FILE` を引き継ぐこと、検査で index と `git status` が変わらないこと
- CLI の終了コード（0 / 1 / 2）と JSON 出力
- 作った偽の鍵が、結果・日本語の報告・CLI の標準出力と標準エラーのどこにも出ないこと

CI と同じランナー（`.github/scripts/Invoke-SumiGuardCiTestSuite.ps1`）を手元の Windows PowerShell 5.1 で流し、
この試験を含む 31 本がすべて合格した（DPAPI に依存する 6 本は既存どおり対象外）。GitLab 上の CI は無く、
GitHub Actions は今は動いていないため、CI での実行結果はまだ無い。

このブランチで stage した 9 ファイルを、この Scanner 自身（PASS）と、手元の Gitleaks 8.30.1
（`gitleaks git --staged --redact`、検知なし）で検査した。どちらの結果も、**そのとき stage していた内容だけ** についてのもので、
リポジトリの履歴全体や、push される履歴全体に秘密が無いことは保証しない。

試験中の git は、グローバル設定とシステム設定を読まない状態（`GIT_CONFIG_GLOBAL` を空のファイルに、`GIT_CONFIG_NOSYSTEM=1`）で
動かした。運用者の Git 設定は変えていない。

## 確かめていないこと

- 実際の pre-commit / pre-push / PreToolUse からの呼び出し（Phase 2 以降）。
- 数百ファイル以上のコミットや、大きなファイルでの速度。
- Git for Windows 以外の git や、古い git（2.25 より前は SHA-1 として扱う）での動作。
- 本物の鍵での検知（使っていない。形式は各社の公開情報と既存のスキャナーのルールからの推定で、各社の仕様の変更に追いつく保証はない）。
- 改行を含むファイル名、非常に長い1行（正規表現の時間切れは ERROR として扱う作りだが、試験していない）。
