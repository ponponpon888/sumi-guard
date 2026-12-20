# まだ止まらなかった5つの形を止める合成測定（2026-12-20 JST）

公開地図の R3 の記録。起点は master `62d1989`（v0.6.0-preview）、候補は `feat/close-gaps-20261220`（v0.7.0-preview、未公開）。WSL2 上の Linux、PowerShell 7.4.6 で、固定の入力と合成ファイルを判定した。危険な操作そのもの、DB への接続、有料の AI API の呼び出しはしていない。

## 前後の数字

| 測定 | 変更前 | 変更後 |
|---|---:|---:|
| 元の停止コーパス 1,063件の見逃し・誤検知 | 0・0 | 0・0 |
| 既知の未対応例（停止5・通過1）の見逃し | 5 | 0（本体コーパスへ移動） |
| 新しい停止コーパス 1,116件（停止607・通過509）の見逃し・誤検知 | 26・0 | 0・0 |
| 1,116件の判定時間　中央値・95%・最長 | 9・33・1,121 ms | 11・47・459 ms |
| 1,116件で予算 1,500 ms を超えた件数 | 0 | 0 |

- 増えたのは停止27件（既知の5件と、その別の書き方22件）と、止めてはいけない似た形26件。追加した通過26件は、変更前も変更後もすべて通過した。
- 1,116件の「変更前」は、`62d1989` のコードに新しい合成ファイルを置き、行番号と未確認理由の照合だけを外して測った。
- 別の環境で先に測った変更前の最長は569 ms、この環境の1,063件では614 ms だった。時間は同じ PC の他の処理で揺れる。
- 追加の22件には、実装と同じ人が考えた形が多い。未知の書き方や実作業での精度を示すものではない。

## 新しく止める形

| 形 | 規則 | 止めない似た形 |
|---|---|---|
| `source x.sh`、`. x.sh`、`. .\x.ps1`（入れ子も） | 中身にある元の規則 | `source ~/.bashrc`、安全なスクリプト、`source <(...)` |
| Python ファイルで、配列や文字列を変数に入れてから `subprocess`・`os.system` に渡す形 | 中身にある元の規則 | 固定の `git status`、表示するだけの文字列 |
| `python -c` の中で固定文字列を連結したコマンド。`join`、f-string、`append` も | 中身にある元の規則。決められないものは SG-STOP-DYNAMIC-EXEC（承認可能） | `sys.executable -m pytest`、`platform.system()` |
| `psql -f`、`--file`、`<` の SQL ファイル。中の `\i`・`\ir`・`\!` も | SQL-DDL、SQL-DELETE-ALL、DB-WIPE | `psql -c "select 1"`、条件付きの削除、`-o` の出力先 |
| `git push --mirror` | SG-STOP-GIT-DESTRUCTIVE（承認可能） | `--dry-run`・`-n`、`git clone --mirror` |

Linux の標準の `.bashrc`、root の `.bashrc`、`/etc/profile`、実物の venv の activate も `source` して、止まらないことを確認した。最長は単独で測って1,136 ms。長い設定ファイルでは時間切れになり得る。その場合は「中身未確認」を記録して通す。

## 途中で見つけて直したこと

- **時間切れで停止が消える**: 検査が予算を超えると、先に見つけた停止まで捨てて通していた。約200行の本物のスクリプトを読む1件が1,652 ms かかり、実際に素通りになった。`source` の中身を読むとこの形が増えるため、見つけ済みの停止は残すようにした。承認できない停止が決まったら、残りの検査は省く。
- **空白を含むパス**: 引用符付きの `C:\Program Files\...\psql.exe` を見逃していた。追加したコーパスで見つけて直した。
- 変更前の StopPipeline はこの環境で 61/63、再実行で 62/63。繰り返し落ちた1件は上の時間切れが原因。もう1件は再実行で通り、原因は特定していない。

## 誤検知の実例

この作業中、開発環境で動いていた SUMI Guard v0.4.0-preview に2回止められた。どちらも**テスト用の文字列を書いただけ**で、push も DB への接続もしない処理だった。止まった2件はコマンド全体が未実行。

| 規則 | 承認 ID | 実際にしようとしたこと |
|---|---|---|
| SG-STOP-GIT-FORCE-PUSH | `3f6a16047673` | 試験用の入力例を JSON に書き出すシェルのヒアドキュメント。文字列に強制 push が含まれていた |
| SG-STOP-SQL-DDL | `74654a4d13f3` | コーパスと合成 SQL ファイルを書き出すヒアドキュメント。文字列に表の削除文が含まれていた |

- 承認はしていない。本人の許可を得て、`tests/` の中に限りファイル書き込みの道具でテストデータを作った。
- 同じ種類の短い例3件を v0.7.0-preview で判定したところ、3件とも止まった（Python のヒアドキュメントで強制 push の文字列・SQL コメントを書く形、`cat` の `.sh` 書き出しで強制 push の文字列を書く形）。**この誤検知は直っていない。** 停止コーパスの誤検知0件には、この3件を含めていない。
- 直すには「書くだけの文字列」と「実行される文字列」をヒアドキュメントの中で見分ける必要があり、見逃しを増やすおそれがあるため、今回の範囲には入れなかった。

## 対象外と、まだ止まらない形

**別のセッションをまたぐ鍵の移動は対象外**（本人決定）。`tests/fixtures/script-inspection-limits/` の停止5件は、次の形が止まらないことを確かめる例に入れ替えた。5件とも止まらなかった。

- `cat x.sql | psql`
- `if …; then . ./x.sh; fi` のように制御構文の中で読み込む形
- `python3 - <<'PY'` のように標準入力で渡す Python
- `getattr` で間接的に呼ぶ Python
- 鍵を別のファイルに写し、別のセッションでそのファイルを送る形

## その他の確認

- StopPipeline 65/65（時間切れでも停止が残ること、読み込んだファイルと SQL の中身に承認が結び付くことの2件を追加）。
- 構文・文字コードの指摘0。PSScriptAnalyzer 1.25.0 は Error 0・Warning 80・Information 97・基準超過0で、v0.6.0 の記録と同数。
- 配布候補 ZIP の SHA256 は `2B373336B8B28EFEB66F0A571FB3D31D66D0B6D96179D05B5439174BCD5A0AFA`。
- 前の版を公開済み v0.6.0-preview に替えた。GitLab Releases から取得した ZIP は `B8B97BC4269847D88C4883A484C353184BBC37F82127B642305192A891B6FE82` と一致した。

この環境に Docker がないため、`docker/release-check/check.py` をコンテナなしで実行した。ネットワークの遮断とイメージの作成は確認していない。

```text
CI inventory                               | PASS
Syntax                                     | PASS
Analyzer                                   | PASS
Stop corpus (1116/1116 cases)              | PASS
Known-limits corpus (6/6 cases)            | PASS
Known inspection gaps (5/5)                | EXCLUDED
Synthetic (15/15)                          | PASS
Build ZIP                                  | PASS
SHA256 + published command                 | PASS
Install                                    | PASS
sumi-guard doctor                          | PASS
sumi-guard test                            | PASS
Uninstall                                  | PASS
Published v0.6.0-preview ZIP SHA256        | PASS
v0.6.0-preview upgrade (no collision)      | PASS
v0.6.0-preview upgrade (PATH collision)    | PASS
Known Linux failures (24/24)               | EXCLUDED
Total                                      | PASS
```

Windows 実機、Windows PowerShell 5.1、実際の Claude Code・Codex での v0.7.0-preview の動作は未確認。
