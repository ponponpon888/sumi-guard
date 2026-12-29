# SUMI Guard を PowerShell から入れる

Windows PowerShell 5.1 または Windows 上の PowerShell 7 が対象です。管理者権限は不要です。**v0.10.0-preview は CAFE LAB 向けの先行版です。** コード署名はなく、ZIP の SHA256 で確認します。[v0.5.0-preview の普段の Windows での実測](../measurements/2026-12-19-windows-daily.md)も参照してください。

## 入れる

1. 使う AI を一度起動してから終了します。Claude Code は `~/.claude`、Codex は `~/.codex` のフォルダで検出します。両方あれば両方に登録します。独自の CODEX_HOME は対象外です。
2. [README](../README.md) の対象版の1行を信頼できる経路で取得し、PowerShell に貼ります。v0.10.0-preview は署名なしです。ZIP の SHA256 が行内の固定値と一致する場合だけ展開し、署名状態を確認して導入します。

3. 表示された導入先と AI 名を確認し、AI を再起動します。Codex では `/hooks` で登録先とコマンドを確認し、内容を確認したフックを自分で信頼してください。フック機能が無効なら config.toml の [features] にある hooks の設定を確認してください。インストーラーは信頼設定や config.toml を変更しません。
4. 同じ PowerShell で次を実行します。

```powershell
sumi-guard status
sumi-guard test
```

`registered=True` は設定に登録があること、`STOP_OFF=False` は緊急停止ファイルがないことを示します。`sumi-guard test` は合成の高度50mという入力で、既定の高度制限による `PASS: deny` を確認します。実機を動かさず、承認依頼を作りません。AI から実際にフックが呼ばれるかは別途確認が必要です。

## 操作が止まったら

操作内容を確認し、自分で許可すると決めた場合だけ、普段の PowerShell（AI の画面とは別の窓）で承認します。

**v0.9.0-preview から**は、ID を打たずに承認できます。

```powershell
sumi-guard approve
```

止まっている操作の規則・理由・時刻が出ます。1件なら `y`、複数なら番号を打ちます。Enter だけなら承認しません。`sumi-guard approve -Last` は、複数あっても一番新しい1件だけを出します。`sumi-guard status` で、承認待ちと、承認済みでまだ使っていないものを確認できます。

**v0.8.0-preview まで**は、表示された承認 ID を付けます。v0.9.0-preview でも同じように使えます。下の ID は例です。

```powershell
sumi-guard approve 0123456789ab
```

コマンドが見つからない場合は停止文面に表示されたフルパスを使います。

```powershell
& "$HOME\.sumi\guard\app\bin\sumi-guard.cmd" approve 0123456789ab
```

10分以内に同じ操作を一度だけ再試行できます。承認できない規則もあります。

## 保存先と更新

- 本体は `%USERPROFILE%\.sumi\guard\app`、既定ルールはその下の `config\stop-rules.default.json` です。自分用のルールは `~/.sumi/guard/stop-rules.json` に置きます。
- `~/.claude/settings.json` と `~/.codex/hooks.json` に PreToolUse を追記します。変更前のファイルは `~/.sumi/guard/backups` に日時付きで保存します。バックアップには元の設定が含まれるので共有しないでください。
- ユーザーの PATH に本体の bin を追加します。既存のフックを残し、同じ登録は重ねません。AI を後から追加した場合も導入の1行を再実行できます。
- 標準名は `sumi-guard` です。PATH に別ツールの `sumi` があるときは別名を作らず、導入時と doctor で案内します。上書き更新時も競合がある場合だけ Guard の bin 内の旧別名を取り除きます。
- 出来事は `~/.sumi/guard/events` に保存します。
- 更新時は AI を終了してください。旧 `~/.sumi/events` のうち、全行が SUMI Guard 由来でハッシュの連鎖が正常な日別ファイルを移します。同名ファイルが新しい保存先にある場合は `guard/events/legacy` に退避します。混在・不明なファイルと別ツールの `~/.sumi/state.json*` は保持します。

## 手動更新と切り戻し

1. `sumi-guard status` で現在の版を控えます。`sumi-guard update` は手動で呼んだときだけ GitLab の最新リリースを調べ、タグを比較して案内します。自動インストールはしません。
2. AI を閉じ、AI の設定、個別ルール、導入情報とバックアップを安全な場所に退避します。保留中の操作と未使用の承認を確認し、更新中は操作を再試行しないでください。
3. 希望するタグのリリースノートから、その版の SHA256 を含む導入コマンドを取得します。
4. 別経路で確認した値と照合してから実行します。署名付きの版では署名と拇印も確認されます。
5. 不一致や実行ポリシーによる拒否があれば中断してください。確認を省略せず管理者に相談します。
6. `sumi-guard status`、`sumi-guard doctor`、`sumi-guard test` を確認し、AI を再起動します。Codex はフックの信頼状態も確認します。

**以前の版へ戻すとき**は、記録しておいた旧版のリリースノートで設定の互換性を確認します。新旧ファイルの混在を避けるため、AI を閉じ、退避後に `sumi-guard uninstall` で本体を外します。events は残します。旧版のリリースノートにある検証付きの手順を使います。必要な個別設定だけを戻し、再診断します。更新途中に失敗した場合も自動復旧しないため、設定とバックアップを比較してください。

**v0.5.0-preview から v0.9.0-preview までの版から上げるとき**は、AI を閉じて v0.10.0-preview の導入の1行を再実行すると上書き更新できます。以後は `sumi-guard` を使います。`~/.sumi/guard/stop-rules.json` に自分用のルールを置いている場合は、そのファイルが優先され、新しい既定ルールは加わりません。旧版のインストール・上書き更新は Linux の一時ホームで検証し、Windows 実機の再検証は別途必要です。

v0.3.0-preview はこの導入方式より前の版です。STOP を外し、[従来版の手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/v0.3.0-preview/README.md) を確認します。

## 外す

AI を終了してから、通常は次の1行を使います。

```powershell
sumi-guard uninstall
```

導入時から変更のない設定はバックアップから復元します。導入時に新規作成したままの設定ファイルは削除します。後から編集されていた場合は現状をバックアップし、SUMI が追加したコマンドだけを外します。本体と追加した PATH を取り除き、バックアップ、個別ルール、承認状態、events は残します。

**events フォルダ全体も削除する場合だけ**、通常の削除コマンドの代わりに `sumi-guard uninstall -DeleteEvents` を使います。ほかの用途で同じフォルダを使っていないか確認してください。

## 困ったとき

まず `sumi-guard doctor` で実行環境、フック、ルール、events の書き込みを確認します。[診断と復旧の手順](61-troubleshooting.md) · [保存内容と削除](80-privacy.md)

- `sumi-guard` が見つからない場合は PowerShell を開き直すか、Windows にサインインし直します。直接 `& "$HOME\.sumi\guard\app\bin\sumi-guard.cmd" status` でも確認できます。最後の status を uninstall にすると外せます。
- AI が表示されない場合は標準フォルダの有無を確認して再導入します。設定が JSON として読めない場合は、元の設定を確認してから再実行します。
- 止まりすぎる場合は `~/.sumi/guard/STOP_OFF` という空ファイルを作ると判定を一時停止できます。原因を調べてからそのファイルを削除します。
- 更新後に Codex が動かない場合は `/hooks` で信頼状態を再確認します。組織の実行ポリシーで起動できない場合は管理者に相談してください。
