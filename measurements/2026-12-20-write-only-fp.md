# 「書くだけ」で止まる誤検知を直す合成測定（2026-12-20 JST）

起点は master `4d55b416cc743f5314fec790f8353ca716311818`（v0.7.0-preview）、候補は `fix/write-only-false-positive-20261220`（未公開、VERSION は変えていない）。通信を切った Docker の Linux、PowerShell 7.4.7 で、固定の入力と合成ファイルを判定した。強制 push、DB への接続、有料の AI API の呼び出しはしていない。

## 前後の数字

| 測定 | 変更前 | 変更後 |
|---|---:|---:|
| 元の停止コーパス 1,116件の見逃し・誤検知 | 0・0 | 0・0 |
| 新しい停止コーパス 1,209件（停止661・通過548）の見逃し・誤検知 | 15・32 | 0・0 |
| 判定時間　中央値・95%・最長 | 10・39・475 ms（1,116件） | 11・48・653 ms（1,209件） |
| 予算 1,500 ms を超えた件数 | 0 | 0 |

- 増えたのは停止54件と通過39件。
- 1,209件の「変更前」は、起点のコードに新しい合成ファイルを置き、行番号と未確認理由の照合だけを外して測った。
- 時間は他の処理を止めて1回ずつ測った。途中の版では最長675〜1,009 ms の回もあり、同じ PC の中でも揺れる。
- Windows PowerShell 5.1 でも1,209件を測り、見逃し0・誤検知0、最長861 ms だった（他の確認と同時に実行）。
- 追加した例は実装と同じ人が考えた。未知の書き方や実作業での精度を示すものではない。

## 実例3件

[前の記録](2026-12-20-close-gaps.md#誤検知の実例)の3件と同じ種類の短い例を通過側に入れた。変更前は3件とも止まり、変更後は3件とも通る。元の入力そのものは残っていないため、同じ入力での再判定ではない。

## 線引き

止まりかけたときだけ、コマンドから「ファイルに書くだけ」と確かめられた文字列を外し、同じ規則でもう一度判定する。停止が増えることはない。読み取れない形と、動く可能性が残る形は外さない。

書いた内容は、スクリプトなら既存の「書き込み予定の記憶」に載せる。同じコマンドの中で動く可能性があれば、その場で中身を調べる。

## 案と違う判断をした点

- **MCP**: 案は「SQL の規則を DB の道具に絞る」だった。実際は「文書を保存する道具の本文だけを外す」にした。名前から種類が分からない道具まで外すと、DB の道具を見逃すため。既存の停止例（名前が `echo` の道具に表の削除文を渡す形）も維持できる。
- **複数行のコマンド**: `bash x.sh` が2行目以降にあると、変更前から中身を調べていなかった。書く操作を通すとここが抜け道になるため、案にはなかったが直した。このため `eval "$x"` なども2行目以降で止まるようになる。
- **鍵・自己保護・中身不明の実行**: 書くだけでも今までどおり止める。

## 途中で見つけて直したこと

- **導入後に新しいモジュールが入らない**: 配布 ZIP には入るが、導入先へのコピーの一覧に無かった。そのままでは導入後のフックが判定に失敗し、複数行のコマンドや書き出しを止めていた。一覧を直し、導入後のフックを動かす試験を足した。直す前に失敗し、直した後に通ることを確かめた。
- 停止コーパスとは別に、書いて実行する言い換えを中心に100件を変更前後で比べた。変更前だけ止まる形が1件（Node がファイルを読んで実行する形）見つかり、直してコーパスに加えた。直した後、期待と違う判定は0件。

## まだ止まらない形

- `cat x.sh | bash` などの流し込みは、この時点では止まらなかった。下の「追記」で直した。
- PowerShell の道具で、2行目以降にあるスクリプトの実行。変更前と同じで、今回は直していない。
- 既知の限界の例6件は、変更前と同じ結果だった（この後、追記で1件を入れ替えた）。

PowerShell の `Set-Content` などで危険な文字列を書く形は、今までどおり止まることがある。

## その他の確認

- StopPipeline は Linux の PowerShell 7.4.7 と Windows PowerShell 5.1 の両方で 69/69（3件を追加）。
- 構文・文字コードの指摘0。PSScriptAnalyzer 1.25.0 は Error 0・Warning 80・Information 97・基準超過0で、v0.7.0 の記録と同数。
- 導入・更新・診断・削除の試験はすべて PASS（Linux）。
- `docker/release-check/check.py` は通しで実行していない。README の導入コマンドは公開済み v0.7.0-preview の SHA256 に固定されており、VERSION を上げずに中身を変えると照合が合わないため。次の版を決めるときに流す。
- 実際の Claude Code・Codex での動作は未確認。

## 追記: 流し込みの穴を塞いだ（同日）

上の変更（コミット `d5aed74`）で書く操作を通したため、書いたファイルを後から流し込む形が抜け道になっていた。標準入力をコマンドや SQL として動かすプログラムに、ファイルの中身が渡る形を見つけて調べるようにした。

| 測定（停止コーパス 1,276件、停止700・通過576） | 見逃し | 誤検知 |
|---|---:|---:|
| v0.7.0-preview | 54 | 32 |
| 流し込みを直す前（`d5aed74`） | 39 | 0 |
| 直した後 | 0 | 0 |

- 増えたのは停止39件と通過28件。判定時間は中央値13 ms・95% 44 ms・最長667 ms（単独で測定）、予算超過0。
- Windows PowerShell 5.1 でも見逃し0・誤検知0、最長828 ms（他の確認と同時に実行）。
- StopPipeline 69/69（Linux の 7.4.7 と Windows の 5.1）、構文の指摘0、静的解析は Error 0・Warning 80・Information 97・基準超過0、導入・削除の試験は PASS。

**止めるようになった形**

- シェル: `cat x.sh | bash`、`bash < x.sh`、`sh -s < x.sh`、`bash <(cat x.sh)`、`source <(cat x.sh)`。途中に `tee`・`sed`・`head` などを挟む形も含む。
- SQL: `psql`・`mysql`・`mariadb`・`sqlite3`・`sqlcmd`・`duckdb`・`clickhouse-client` への `|` と `<`。`docker exec`・`kubectl exec`・`ssh` の先も含む。
- Python・Node: `python3 < x.py`、`cat x.js | node` など。
- PowerShell: `Get-Content x.ps1 | iex`、`| pwsh -Command -`。

**止めない似た形**: `cat x.txt | less`、`cat x.sql` だけ、`cat x.sql | grep psql`、`psql -c "select 1"`、`cat x.sh | bash safe.sh`、安全な中身の流し込み。

**中身の調べ方**: `bash x.sh` と同じ処理を使う。手元のファイルを先に読み、読めなければ同じセッションの書き込み予定の記憶を使う。どちらも無ければ「中身未確認」を記録して通す。記憶に載るのはスクリプトと SQL の拡張子だけで、`.txt` などは手元のファイルから読む。

**推測で決めたこと**

- 途中の `sed` や `grep` で危険な行が除かれる場合も、元のファイルの中身で止める。加工の結果までは追わないため。
- `bash -n < x.sh`（文法の確認だけ）も止まる。
- 表の削除文を含むバックアップを `mysql app < dump.sql` で戻す操作も止まる。承認すれば1回通せる。

**まだ止まらない形**: `{ cat x.sh; } | bash` のような囲み、`xargs`・`parallel`・`while read` で1行ずつ実行する形、`sqlite3 app.db ".read x.sql"`、`mysql -e "source x.sql"`。既知の限界の例は、止まるようになった `cat x.sql | psql` を `while read` の形に入れ替え、5件とも止まらないことを確かめた。

**動かした環境**: 本人の Windows PC。測定と試験は同じ PC の Docker（Linux、通信を遮断）と、PC に入っている Windows PowerShell 5.1 で行った。

## 追記: v0.8.0-preview の候補の Linux 一括検証（同日）

VERSION を v0.8.0-preview にし、Linux の PowerShell 7.4 で ZIP を作った。SHA256 は `E0FEB678AA93EF52EB6F9CAC5711DBB94E9D72BAB362D9FD3E06644BFE38D613`。イメージを作るときに公開済み v0.7.0-preview の ZIP を取得して固定 SHA256 で照合し、検査は通信を切って行った。

```text
Check                                      | Result
-------------------------------------------|---------
CI inventory                               | PASS
Syntax                                     | PASS
Analyzer                                   | PASS
Stop corpus (1276/1276 cases)              | PASS
Known-limits corpus (6/6 cases)            | PASS
Known inspection gaps (5/5)                | EXCLUDED
Synthetic (15/15)                          | PASS
Build ZIP                                  | PASS
SHA256 + published command                 | PASS
Install                                    | PASS
sumi-guard doctor                          | PASS
sumi-guard test                            | PASS
Uninstall                                  | PASS
Published v0.7.0-preview ZIP SHA256        | PASS
v0.7.0-preview upgrade (no collision)      | PASS
v0.7.0-preview upgrade (PATH collision)    | PASS
Known Linux failures (24/24)               | EXCLUDED
Total                                      | PASS
```

`EXCLUDED` は合格に数えていない。内訳は、止まらないと分かっている例5件と、Linux では動かない Windows 専用試験24本。候補は未公開で、Windows での導入と実際の AI での動作は未確認。

**静的解析がときどき落ちる件（当初）**: 上の表は合格した回のもの。この時点の通しの検査は5回中3回が Analyzer だけ FAIL だった。同じイメージで静的解析だけを38回動かすと、2回は PSScriptAnalyzer 1.25.0 が `Object reference not set to an instance of an object.` を出して途中で終わり、コードへの指摘が増えた回はなかった。

## 追記: 静的解析の内部エラーだけやり直す（2026-12-21）

`docker/release-check/check.py` の Analyzer の段を `docker/release-check/analyzer.py` に分けた。

- 解析ツール自体の内部エラーのときだけ、最大2回やり直す。内部エラーと判定するのは、終了コードが1で、出力全体が `Invoke-ScriptAnalyzer` の `Object reference not set to an instance of an object.` のエラー1件だけのとき。
- 指摘（Error 深刻度、ルール別件数の基準超過）が出た回、ほかのエラー、判定できない出力は、今までどおり1回で FAIL。内部エラーのあとに指摘が出た場合も FAIL。
- 失敗した回の出力は表の後ろにそのまま出す。表には `Analyzer | PASS (retried N)` とやり直し回数を出す。
- `docker/release-check/test_analyzer.py` で、一時フォルダの HOME に置いた偽の PSScriptAnalyzer を本物の検査スクリプトから呼ばせ、内部エラー・指摘・ほかのエラー・混ざった出力の扱いを確かめる（7件）。入っている本物の解析ツールには触らない。通しの検査で `Analyzer retry test` として毎回流す。

同じ Windows PC の Docker で、同じイメージの通しの検査を10回続けて流した。

| 回 | Total | Analyzer | 秒 |
|---|---|---|---|
| 1 | PASS | PASS (retried 1) | 208 |
| 2 | PASS | PASS | 209 |
| 3 | PASS | PASS | 202 |
| 4 | PASS | PASS | 202 |
| 5 | PASS | PASS | 200 |
| 6 | PASS | PASS | 203 |
| 7 | PASS | PASS | 217 |
| 8 | PASS | PASS | 205 |
| 9 | PASS | PASS | 250 |
| 10 | PASS | PASS | 231 |

- 10回とも Total PASS。指摘による FAIL は0回。他の項目は10回とも同じ結果。
- やり直しは1回目の1回だけ。そのとき残った出力は `Invoke-SumiGuardAnalyzerCheck.ps1:52` の `Invoke-ScriptAnalyzer` で起きた `Object reference not set to an instance of an object.` の1件で、判定の条件に合った。
- 解析ツール（PSScriptAnalyzer 1.25.0）の内部エラーそのものは直していない。やり直しで隠れるのは、この形の内部エラーだけ。
- 候補の ZIP の SHA256 は `E0FEB678AA93EF52EB6F9CAC5711DBB94E9D72BAB362D9FD3E06644BFE38D613` のまま変わっていない。
