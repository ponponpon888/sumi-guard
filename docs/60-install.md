# SUMI Guard を PowerShell から入れる

Windows PowerShell 5.1 または Windows 上の PowerShell 7 を使います。管理者権限は不要です。このページは開発中の手順です。以下の1行は master に導入ファイルが公開されてから使えます。

## 入れる

1. 使う AI を一度起動してから終了します。Claude Code は `~/.claude`、Codex は `~/.codex` のフォルダで検出します。両方あれば両方に登録します。独自の CODEX_HOME は対象外です。
2. 自分の PowerShell に以下の1行を貼ります。GitLab の master からスクリプトと本体の ZIP を取得し、その場で実行します。配布元と内容を信頼できる場合だけ実行してください。

```powershell
irm https://gitlab.com/shingokumon-group/sumi-guard/-/raw/master/install.ps1 | iex
```

3. 表示された導入先と AI 名を確認し、AI を再起動します。Codex では `/hooks` で登録先とコマンドを確認し、内容を確認したフックを自分で信頼してください。フック機能が無効なら config.toml の [features] にある hooks の設定を確認してください。インストーラーは信頼設定や config.toml を変更しません。
4. 同じ PowerShell で次を実行します。

```powershell
sumi status
sumi test
```

`registered=True` は設定に登録があること、`STOP_OFF=False` は緊急停止ファイルがないことを示します。`sumi test` は合成の高度50mという入力で、既定の高度制限による `PASS: deny` を確認します。実機を動かさず、承認依頼を作りません。AI から実際にフックが呼ばれるかは別途確認が必要です。

## 操作が止まったら

操作内容を確認し、自分で許可すると決めた場合だけ、表示された承認 ID を使います。下の ID は例です。

```powershell
sumi approve 0123456789ab
```

10分以内に同じ操作を一度だけ再試行できます。承認できない規則もあります。

## 保存先と更新

- 本体は `%USERPROFILE%\.sumi\guard\app`、既定ルールはその下の `config\stop-rules.default.json` です。自分用のルールは `~/.sumi/guard/stop-rules.json` に置きます。
- `~/.claude/settings.json` と `~/.codex/hooks.json` に PreToolUse を追記します。変更前のファイルは `~/.sumi/guard/backups` に日時付きで保存します。バックアップには元の設定が含まれるので共有しないでください。
- ユーザーの PATH に本体の bin を追加します。既存のフックを残し、同じ登録は重ねません。AI を後から追加した場合も導入の1行を再実行できます。
- 出来事は `~/.sumi/events` に保存します。

## 外す

AI を終了してから、通常は次の1行を使います。

```powershell
sumi uninstall
```

導入時から変更のない設定はバックアップから復元します。導入時に新規作成したままの設定ファイルは削除します。後から編集されていた場合は現状をバックアップし、SUMI が追加したコマンドだけを外します。本体と追加した PATH を取り除き、バックアップ、個別ルール、承認状態、events は残します。

**events フォルダ全体も削除する場合だけ**、通常の削除コマンドの代わりに `sumi uninstall -DeleteEvents` を使います。ほかの用途で同じフォルダを使っていないか確認してください。

## 困ったとき

まず `sumi doctor` で実行環境、フック、ルール、events の書き込みを確認します。[診断と復旧の手順](61-troubleshooting.md) · [保存内容と削除](80-privacy.md)

- `sumi` が見つからない場合は PowerShell を開き直すか、Windows にサインインし直します。直接 `& "$HOME\.sumi\guard\app\bin\sumi.cmd" status` でも確認できます。最後の status を uninstall にすると外せます。
- AI が表示されない場合は標準フォルダの有無を確認して再導入します。設定が JSON として読めない場合は、元の設定を確認してから再実行します。
- 止まりすぎる場合は `~/.sumi/guard/STOP_OFF` という空ファイルを作ると判定を一時停止できます。原因を調べてからそのファイルを削除します。
- 更新後に Codex が動かない場合は `/hooks` で信頼状態を再確認します。組織の実行ポリシーで起動できない場合は管理者に相談してください。
