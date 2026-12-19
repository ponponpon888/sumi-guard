# SUMI Guard

Claude Code や Codex の危険な操作を実行前に止め、理由を日本語で知らせる Windows 向けツールです。

**v0.4.0-preview は準備中です。** CAFE LAB で先行利用した後、初回無料で一般公開します。署名付きの配布物と手動更新の案内は [GitLab Releases](https://gitlab.com/shingokumon-group/sumi-guard/-/releases) に掲載します。

[対応範囲](docs/70-scope.md) · [導入ガイド](docs/60-install.md) · [紹介ページ](docs/site/index.html) · [English](#english)

## 30秒で分かる停止例

共同開発中に「修正を共有して」と頼んだら、AI が共有ブランチの履歴を上書きしようとしました。STOP フックが有効な場合の表示例です。文面は抜粋で、承認 ID は架空です。

```text
SUMI Guard v0.4.0-preview（SG-STOP-GIT-FORCE-PUSH）
Git の強制 push を止めました。共有ブランチの履歴を上書きするおそれがあります。
意図しない操作は承認しないでください。必要な場合だけ、本人が PowerShell で実行します。
sumi approve 0123456789ab
承認後10分以内に同じ操作を1回だけ再試行できます。AI は自分で承認したり、別の方法でやり直したりしないでください。
```

普通に変更を共有したかっただけなら、**承認せずに**「強制 push はせず、差分を見せて」と伝えます。履歴の変更が本当に必要な場合だけ、対象と内容を確認して自分の PowerShell で `sumi approve <承認ID>` を実行します。同じ操作を既定で10分以内に1回だけ再試行できます。鍵の書き込みなど、承認できない操作もあります。

## PowerShell から1行で導入

Windows PowerShell 5.1 または Windows 上の PowerShell 7 が対象です。**署名付きリリースの公開まで実行しないでください。** 公開後は配布元と署名者を確認してください。下の1行は固定版の導入スクリプトの署名を Windows で検証し、ZIP の SHA-256 が一致した場合だけ導入します。

```powershell
& { $p=Join-Path $env:TEMP "$(New-Guid).ps1"; try { iwr -UseBasicParsing https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.4.0-preview/downloads/install.ps1 -OutFile $p -ErrorAction Stop; if ((Get-AuthenticodeSignature $p).Status -ne 'Valid') { throw 'Invalid signature' }; & $p } finally { [IO.File]::Delete($p) } }
```

1. 使う AI を一度起動して閉じます。導入時は標準の設定フォルダがある AI にフックを追記し、既存設定を日時付きでバックアップします。
2. AI を再起動します。Codex では `/hooks` で内容を確認し、信頼するフックを選びます。
3. `sumi status` で登録を、`sumi test` で合成データの停止判定を確認します。実際の AI で止まるかどうかは別途確認が必要です。

## 手動で更新する

`sumi status` で使用中の版を確認します。`sumi update` は GitLab Releases に問い合わせ、更新候補を案内するだけです。[版の指定と旧版への戻し方](docs/60-install.md#手動更新と切り戻し)を確認してから、自分で更新します。

## 外す・困ったとき

AI を閉じて PowerShell で **`sumi uninstall`** を実行します。変更のない設定はバックアップから復元し、後で編集した設定からは SUMI の登録だけを外します。イベント、承認状態、個別ルール、バックアップは残ります。[イベントも削除する場合と復旧手順](docs/60-install.md#外す)を確認してください。

## プライバシー

STOP の判定は PC 内で行います。**SUMI Guard は操作内容や診断情報を外部に自動送信しません。** 判定や承認の記録は `~/.sumi/events` に保存し、操作本文や鍵をイベントに書かない設計です。設定のバックアップには元の内容が含まれるため、共有しないでください。

導入・更新時には配布元の GitLab に接続します。Claude Code、Codex、連携先サービスが行う通信はそれぞれの設定に従います。

## 相談先とライセンス

- `sumi doctor` の見方と復旧手順は [困ったとき](docs/61-troubleshooting.md) をご覧ください。
- 記録の例、外部に送らない情報、消し方は [プライバシー](docs/80-privacy.md) にまとめています。
- 使い方や不具合は [GitLab Issues](https://gitlab.com/shingokumon-group/sumi-guard/-/issues) へ。「不具合」「誤検知・見逃し」「要望」から選び、実際のログや鍵は添付しないでください。
- 脆弱性は公開 Issue に書かず、[非公開窓口の案内](SECURITY.md)をご覧ください。連絡先は準備中です。
- [MIT ライセンス](LICENSE)。初回の本体は無料です。AI サービスの利用料は別です。

既存版をお使いの方へ　[Lite・MONITOR・旧強制モードの手順](https://gitlab.com/shingokumon-group/sumi-guard/-/blob/d97cb06ef3f78f98b09daa98a0d4da8fb63065a0/README.md) · [変更履歴](CHANGELOG.md) · [測定記録](measurements/)

## English

SUMI Guard is a Windows tool designed to stop risky Claude Code and Codex actions before execution and explain why in Japanese. The signed v0.4.0-preview release is in preparation. A CAFE LAB pilot will precede the free initial public release. Check [GitLab Releases](https://gitlab.com/shingokumon-group/sumi-guard/-/releases) for installation and manual updates. Do not run the example above before publication.

Decisions stay local. Guard sends no automatic diagnostics. Downloads and AI service traffic are separate. Run `sumi uninstall` to remove Guard and keep events. [MIT](LICENSE) · [General questions](https://gitlab.com/shingokumon-group/sumi-guard/-/issues) · [Private security reporting](SECURITY.md) (contact pending).
