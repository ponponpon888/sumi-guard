# Git pre-commit で Secret Scanner を動かす（Issue #1 Phase 2）

`git commit` の直前に、SUMI Guard Secret Scanner（[docs/47](47-secret-scanner.md)）を自動で動かす
pre-commit フックを、入れる・確かめる・外すための道具。

> **Git のフックは完全な防御ではない。** `git commit --no-verify` で飛ばせる。フックのファイルは
> リポジトリの中にあり、AI も含めて書き換えられる。止められない経路は下の「防御できない経路」にまとめた。
> このフックは「うっかりコミットする事故」を手前で止めるためのもので、悪意のある操作は止められない。

## 使い方

`-Action` と `-RepositoryPath` は必須。既定値はなく、いまのフォルダに勝手に入れることはない。
Git の設定（グローバル・システム・`core.hooksPath`）は変えない。

```powershell
# 入れる
.\tools\Invoke-SumiGuardGitHookSetup.ps1 -Action Install -RepositoryPath C:\Dev\my-app

# 状態を確かめる（何も書かない）
.\tools\Invoke-SumiGuardGitHookSetup.ps1 -Action Status -RepositoryPath C:\Dev\my-app

# 外す（SUMI Guard が書いた、改変されていないフックだけを消す）
.\tools\Invoke-SumiGuardGitHookSetup.ps1 -Action Uninstall -RepositoryPath C:\Dev\my-app
```

- `-PowerShellPath`: フックが起動する PowerShell。既定は Windows PowerShell 5.1（`%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`）。
  PowerShell 7 にする場合は `pwsh.exe` のフルパスを渡す。
- `-ScannerPath`: フックが動かす Scanner。既定はこの道具の隣の `tools\Invoke-SumiGuardSecretScanner.ps1`。
- `-AcceptSharedHooks`: フックのフォルダが他の worktree などと共有されているときに、影響を確かめたうえで付ける（下の「worktree と共有フック」）。
- `-OutputFormat Json`: 結果を JSON で受け取る。
- 終了コード
  - Install: `0` = 入れた・すでに同じものが入っている・SUMI Guard 自身のフックを新しいパスに置き換えた、`1` = 安全のため止めた、`2` = エラー
  - Status: `0` = INSTALLED、`1` = それ以外の状態、`2` = エラー
  - Uninstall: `0` = 外した・もともと無い、`1` = 安全のため止めた、`2` = エラー

Install を同じ引数で何度流しても、2回目以降は何も変えない（`ALREADY_INSTALLED`）。

## 状態（Status）

- `NOT_INSTALLED`: pre-commit フックがない。
- `INSTALLED`: SUMI Guard のフックが、書いたときのまま入っていて、Scanner と PowerShell がある。
- `CONFLICT`: SUMI Guard 以外の pre-commit フックがある（またはシンボリックリンクやフォルダ）。
- `MODIFIED`: SUMI Guard の識別コメントはあるが、中身が SUMI Guard の書く内容と一致しない。
- `BROKEN`: SUMI Guard のフックのままだが、指している Scanner か PowerShell がない。このままでは **すべてのコミットが止まる**。

SUMI Guard のフックかどうかは、識別コメントでは決めない。フックに書かれた Scanner と PowerShell のパスから、
SUMI Guard が書くはずの内容を作り直し、**バイト単位で一致したときだけ** SUMI Guard のフックとみなす。
識別コメントだけを書いた別のファイルは MODIFIED になり、上書きも削除もされない。

## フックの動き

- `#!/bin/sh` のシェルスクリプト（LF 改行、BOM なし）。Git for Windows は先頭の `#!` を見て、同梱の sh で動かす。
- PowerShell を `-NoLogo -NoProfile -NonInteractive -File` で起動し、Scanner を動かす。**`-ExecutionPolicy` は付けない**
  （実行ポリシーを緩めない）。実行ポリシーで Scanner が動かせない端末では、すべてのコミットが止まる。
- Git はフックを作業ツリーの一番上のフォルダで動かし、`git commit -a` や `git commit <パス>` のときは一時的な index を
  `GIT_INDEX_FILE` で渡す。フックはこの環境変数に触れず、そのまま Scanner に引き継ぐ。Scanner は、そのコミットが
  実際に記録する index を検査する。
- コミットを通すのは、**Scanner の終了コードが 0 で、かつ Scanner が `SUMI Guard Secret Scanner: PASS` の行を出したとき
  だけ**。Git for Windows の sh は、実行形式でないファイルを sh のスクリプトとして動かすため、終了コード 0 だけでは
  Scanner が動いた証明にならない（試験で、空のファイルを PowerShell として指定するとコミットが通ってしまうことを確認し、
  この条件を足した）。
- 止まる場合: BLOCK（秘密情報を検出）、ERROR（検査を完了できない）、Scanner が見つからない、PowerShell が見つからない・
  起動できない、実行ポリシーで Scanner が動かない、予期しない終了コード、PASS の行が出ない。

## BLOCK と ERROR の違い

- **BLOCK**: stage した内容に、秘密情報の可能性があるものが見つかった。ファイル名・行番号・ルールID・対応方法が出る。
  値は出ない。その値をファイルから消して、環境変数や秘密情報の管理機能に移してから、コミットし直す。
- **ERROR**: 検査を最後まで完了できなかった（git の失敗、10MiB を超えるファイル、未解決の衝突など）。秘密情報が
  あるかどうかは分からない。安全とは判定していないので止める。理由のコードを見て原因を取り除く。

## 誤検知のとき

今回は、誤検知を強制的に許可する仕組みを作っていない（行内の許可コメントも、値を書いた許可リストもない）。

1. 本当に公開してよい値か、テスト用の値かを確かめる。テスト用の値は、`your-…`・`example`・`dummy`・`xxxx`・`<…>` などの
   プレースホルダーにすると検知されない（[docs/47](47-secret-scanner.md) の「誤検知対策の考え方」）。
2. それでも避けられないときは、内容を自分で確かめたうえで、その1回だけ `git commit --no-verify` でコミットする。
   これはフックを飛ばす操作で、記録は残らない。
3. 誤検知の例を、値を含めずに（ルールIDと状況だけ）Issue に書く。

## 既存の pre-commit フックがあるとき

- Install は既存のフックを上書きしない（`CONFLICT` または `MODIFIED` で止まる）。既存のフックの中身はそのまま残る。
- 両方を動かしたいときは、既存のフックの中から Scanner を呼ぶ形に、運用者が自分で書き換える（今回の道具は、つなぐ機能を持たない）。
  その場合、そのファイルは SUMI Guard のフックとはみなされない（Status は `CONFLICT`）。
- SUMI Guard のフックを書き換えた場合は `MODIFIED` になり、Install も Uninstall も触れない。戻したいときは、そのファイルを
  運用者が自分で消してから Install し直す。

## Scanner を移動・削除したとき

フックは Scanner と PowerShell のフルパスを持っている。どちらかを移動・削除すると `BROKEN` になり、**すべてのコミットが止まる**
（検査できないものを通さないため）。

- 新しい場所の SUMI Guard の `tools\Invoke-SumiGuardGitHookSetup.ps1` から Install を流し直す。改変されていない SUMI Guard の
  フックなら、新しいパスの内容に置き換わる（`UPDATED`）。
- やめる場合は Uninstall を流す（`BROKEN` の SUMI Guard のフックも外せる）。

## worktree と共有フック

Git がフックを探すフォルダは `git rev-parse --git-path hooks` で求める（`core.hooksPath` に従う）。そのフォルダが
このリポジトリの外や他の worktree からも使われる場合、そこに入れたフックはそれらすべてのコミットに効く。

- **常に拒否**（`-AcceptSharedHooks` でも入れない）
  - `core.hooksPath` がユーザー全体（global）、システム（system）、コマンドライン・環境変数で指定されている
  - フックのフォルダ（または Git のフォルダ、`.git\hooks`）がシンボリックリンクやジャンクション
- **`-AcceptSharedHooks` を付けたときだけ入れる**
  - リポジトリに worktree が2つ以上ある（フックは全 worktree で共有される）
  - `core.hooksPath` がリポジトリの外を指している（他のリポジトリと共有されている可能性がある）
  - `core.hooksPath` が作業ツリーの中を指している（フックのファイルがコミットされたり、共有されたりする可能性がある）
- Uninstall も、同じ条件で `-AcceptSharedHooks` を求める（外すと他の worktree の守りも外れるため）。
- `core.hooksPath` が設定されていて、そのフォルダが無いときは、作らずに止める。

## 防御できない経路

- `git commit --no-verify`（試験で、フックが飛ばされてコミットできることを確認した）
- フックのファイルの削除・書き換え、`git -c core.hooksPath=…` での一時的な差し替え
- フックを使わない Git クライアント、`git commit-tree` などの低レベルの操作
- `git rebase`・`git cherry-pick`・`git merge`（マージコミットでは pre-commit ではなく pre-merge-commit が動く）など、
  pre-commit を通らないコミットの作り方
- `git commit --amend` で、修正前のコミットにすでに入っていた内容（Scanner は HEAD との差分を見るため、前のコミットの
  内容は検査し直さない）。push する前の検査（Phase 3）で補う
- GitLab / GitHub の Web 画面や API からの直接のコミット、別の端末・別のクローン
- Scanner のルールにない種類の鍵、分割・符号化・圧縮された値（[docs/47](47-secret-scanner.md)）

## 困ったときの戻し方

- **すべてのコミットが止まる**: Status を見る。
  - `BROKEN` なら Scanner か PowerShell が見つからない。Install を流し直すか、Uninstall で外す。
  - `INSTALLED` なのに ERROR になるなら、Scanner を手で動かして理由のコードを見る
    （`.\tools\Invoke-SumiGuardSecretScanner.ps1 -RepositoryPath <リポジトリ>`）。
  - 「did not finish as expected」と出るなら、その PowerShell で Scanner が動かせていない（実行ポリシー、ファイルの権限）。
- **急いでコミットしたい**: 内容に秘密情報が無いことを自分で確かめたうえで、`git commit --no-verify`。そのあと原因を直す。
- **フックを手で外したい**: Uninstall を使う。Uninstall が止まる（`MODIFIED`・`CONFLICT`）なら、それは SUMI Guard が
  書いたままのファイルではない。中身を確かめてから、運用者が自分で `<フックのフォルダ>\pre-commit` を消す。
- **Install が途中で失敗した**: フックは一時ファイルに書いて読み戻してから、置き換えている。失敗したときは一時ファイルを
  消すので、中途半端なフックは残らない。Status で状態を確かめてから、流し直す。

## 確かめたこと（2026-11-24）

`tests/Invoke-GitHookSetupTests.ps1`（20項目。使い捨てのリポジトリ、Scanner のコピー、実行時に作った偽の鍵だけを使い、
**本物の `git commit` を流して**、終了コードとコミットが作られたかを確かめる）を、Windows PowerShell 5.1.26100（フックは
`powershell.exe` を起動）と PowerShell 7.6.10（フックは空白を含むパスの `pwsh.exe` を起動）の両方で流し、どちらも 20/20 合格した。
git は 2.52.0（Git for Windows）。

- Install（中身が生成した内容と一致、`#!/bin/sh`、LF、BOM なし、`-ExecutionPolicy` なし、一時ファイルが残らない）、再実行で書き換えない
- Status の5状態（識別コメントだけのファイルは MODIFIED、Scanner を消すと BROKEN）
- 安全なコミットは通り、偽の鍵を含むコミットは止まって HEAD が変わらず、stage した内容も残る
- Scanner の ERROR（10MiB を超えるファイル）で止まる。代わりの Scanner で、終了コード 0 だけ・PASS の行と 1・3・7・255 では
  止まり、0 と PASS の行の組み合わせだけが通る
- Scanner が無い、PowerShell が無い、PowerShell として指定したものが起動できない、実行ポリシー（Restricted）で Scanner が
  動かない、のどれでも止まる
- `git commit -a`、`git commit <パス>`（index にある別の秘密は、そのコミットに入らないので止めない）、`git commit --amend`、
  部分的な stage、初回コミット
- 既存のフック・改変したフックを、Install も Uninstall も変えない
- `core.hooksPath`（`.git` の中なら入れる、作業ツリーの中は承認が要る、フォルダが無ければ止める）
- 共有フック: worktree が2つ以上（承認なしは拒否、承認すると共有のフォルダに入り、他の worktree のコミットも止まる）、
  リポジトリの外の `core.hooksPath`、ユーザー全体の `core.hooksPath`（承認があっても拒否）、ジャンクション（承認があっても拒否）
- 日本語と空白を含むリポジトリのパス・Scanner のパス・ファイル名
- CLI は `-RepositoryPath` なしでは動かず、いまのフォルダに入れない。終了コード
- `git commit --no-verify` でフックが飛ばされること（限界の確認）
- 偽の鍵が、結果・日本語の報告・CLI の出力・`git commit` の出力のどこにも出ないこと

試験の中だけ、`PSExecutionPolicyPreference` を外して、フックの PowerShell が端末の実行ポリシーで動くようにした
（Claude Code の PowerShell ツールからの実行では、この環境変数で Process スコープが Bypass になっていたため）。
グローバルの Git 設定は、試験用フォルダの中のファイル（`GIT_CONFIG_GLOBAL`）だけを使い、運用者の設定は読み書きしていない。

## 確かめていないこと

- 運用者の実際のリポジトリへの導入（今回はどこにも入れていない）
- Git for Windows 以外の Git、Git 2.31 より前（`--path-format=absolute` が必要）
- GUI の Git クライアント（Visual Studio、GitHub Desktop、SourceTree など）からのコミット
- 実行ポリシーが AllSigned の端末（Restricted で止まることは確かめた）
- 端末の文字コードによる、フックの日本語の出力の表示（Git Bash などで文字化けする可能性がある。判定には影響しない）
- Scanner の速度（大きなコミットでのコミットの待ち時間）
