# STOP 既定ルールの合成測定（2026-12-18）

MR !17 の 759309ef4998c6a71f456eed13933966b13d2df4 を Linux の一時作業先に fetch。PowerShell 7.4.6 で、同じ455件を変更前後の既定設定で測定した。変更前は元の regex、変更後は SQL の2規則だけ sql_regex で前処理する。既存の regex 設定は従来どおり本文で判定する。

|ルール（SG-STOP- を省略）|前 正しく停止|前 見逃し|前 誤検知|後 正しく停止|後 見逃し|後 誤検知|
|---|---:|---:|---:|---:|---:|---:|
|SQL-DDL|50|18|32|68|0|0|
|SQL-DELETE-ALL|12|21|4|33|0|0|
|RM-ROOT|15|31|0|46|0|0|
|GIT-FORCE-PUSH|16|4|2|20|0|0|
|DOWNLOAD-EXEC|24|4|0|28|0|0|
|ENV-READ|37|0|5|37|0|0|
|PROD-CHANGE|18|2|0|20|0|0|
|SECRET-WRITE|9|0|0|9|0|0|
|合計|181|80|43|261|0|0|

should-stop は261件、should-pass は194件。別の規則で停止した場合は期待側に見逃し、発火側に誤検知を計上する。今回は該当なし。汎用ロボット例はコーパス対象外で、既存テストで確認した。

## 作り方と再測定

開発コマンドを Bash と PowerShell に振り分け、オプション順、引用符、パス、改行を変えた。SQL は psql と MCP の query・sql で同じ文を比較し、echo の message も加えた。Write・Edit・apply_patch の偽鍵は @FAKE_TOKEN@ として保存し、測定時だけ部品から組み立てる。両 JSONL は apply_patch で作成した。コマンドを実行せず、PreToolUse 相当の入力を Action → StopPolicy に渡す。

実例として、Python の生成スクリプトを書き込むシェル入力が SG-STOP-SQL-DDL で拒否された（承認ID 79219b13b503、未承認）。SQL はテスト用文字列だった。should-pass.jsonl の先頭2行に縮約例を収録。引用した終端記号で cat が書き出すヒアドキュメントを SQL 判定から除き、後続の SQL 実行と psql へのパイプは停止対象に残した。元の操作全体の再実行はしていない。

リポジトリ直下で次を実行する。変更前は基点から取り出した既定 JSON を -RulePath で指定する。間違いはファイル名と行番号で追える。

~~~powershell
./tools/Measure-SumiGuardStopRules.ps1
./tools/Measure-SumiGuardStopRules.ps1 -Format Json
./tests/Invoke-StopPipelineTests.ps1
~~~

## 確認範囲と既知の穴

- Linux で docker/Invoke-SumiGuardDockerCheck.ps1 を直接実行。構文・文字コード141ファイル指摘なし、StopPipeline 32/32。PSScriptAnalyzer 1.24.0 はエラー0件、既知の PSUseSingularNouns 17件（基準16件）で全体は失敗。変更ファイルへの指摘なし。Windows 5.1 と Docker build/run はこの環境で未実施。
- 250ms の上限は各正規表現に適用し、今回タイムアウトなし。入力全体の処理時間の保証はない。調整にも使った合成例であり、日常利用での誤検知率は未測定。
- SQL の字句処理は単純な引用とコメントまで。ドル引用、入れ子コメント、サブクエリ内だけの WHERE、動的 SQL は誤判定し得る。複数引数の MCP や複雑なシェル入力は元の本文を広く走査するため、データ中の SQL でも止まり得る。ファイル書き込み後に別のコマンドで中身を実行する流れは追跡しない。
- シェルの関数・別名や変数展開、オプション全組合せは解釈しない。SQL 以外の規則はヒアドキュメント内のコマンド例にも反応し得る。実測したブロックの縮約例が通っても、複数種類の危険操作を含む元の生成スクリプトが通る保証はない。

## 推測で決めたこと

強制更新を単独では指定しない --force-if-includes は通し、--force-with-lease と本番指定 --target production は止める。再帰削除は強制オプションの有無にかかわらずルートやホーム全体なら止める。

## 指示外に触れたこと

正規表現を過度に複雑にしないため StopPolicy に SQL 用の選択式前処理を追加した。Action と承認用ハッシュは変更していない。検査用の PSScriptAnalyzer は一時ディレクトリに展開した。
