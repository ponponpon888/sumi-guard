# SUMI Guard の配布手順

対象は Windows 向けの署名付き v0.4.0-preview。CAFE LAB で先行利用した後、GitLab Releases で初回無料公開する。更新は手動。ここでは配布の手順を定める。証明書の取得、Windows 実機の確認、タグ作成、一般公開は未実施。

## 1. 版を決める

[VERSION](../VERSION) の1行を本体の版とする。形式は `vX.Y.Z-preview` または `vX.Y.Z`。タグと一致させる。モジュール固有のバージョンとは別に管理する。導入案内、sumi status、停止文面は同梱の VERSION を使う。導入スクリプトの既定版はビルド時に埋め込む。

CHANGELOG、README、紹介ページ、導入ガイドの版と配布先を確認し、[リリースノートのひな形](release-notes-template.md) を埋める。公開済みタグの差し替えはせず、修正版は新しい版にする。

## 2. 証明書を選ぶ

| 選択肢 | 用途と条件 |
|---|---|
| 自己署名 | 管理できる隔離環境で署名手順を試す場合。検証端末側で信頼設定の管理が必要。一般利用者にルート証明書の追加を求めない。 |
| 信頼された認証局のコード署名証明書 | **一般公開に推奨。** 発行者名、費用、更新期限、Windows の署名ツールと秘密鍵の保管方式の互換性を確認する。 |

所有者が署名担当と代理担当、タイムスタンプサービス、鍵の紛失・失効時の連絡先を決める。秘密鍵は署名端末または対応トークン内で管理する。リポジトリ、共有ランナー、ZIP、Issue に秘密鍵、PFX、PIN を置かない。公開するのは署名者名と公開証明書の拇印。配布元とは別の信頼できる経路でも利用者に伝える。

## 3. 配布物を作る

リポジトリ直下で実行する。ビルドは一時ディレクトリに明示したファイルだけをコピーする。既存の出力先は上書きしない。

### 未署名の確認用

```powershell
.\tools\Build-SumiGuardRelease.ps1 -OutputDirectory .\dist\candidate
```

テスト、測定記録、開発キット、CI 設定、利用者の設定やイベントは含めない。確認用ファイルは配布禁止。証明書なしで `Sign-SumiGuardRelease.ps1` を単独実行すると、案内だけを出して終了する。

### 公開用

承認済みのコミットをクリーンな Windows 作業先に取得する。署名者の CurrentUser の My ストアでコード署名証明書を選ぶ。以下の変数には選択した公開証明書の拇印と、発行元が案内する対応タイムスタンプ URL を設定する。

```powershell
Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Select-Object Subject, Thumbprint, NotAfter
$thumbprint = Read-Host 'Certificate thumbprint'
$timestamp = Read-Host 'Timestamp server URL'
if (-not $thumbprint -or -not $timestamp) { throw 'Signing parameters required' }
.\tools\Build-SumiGuardRelease.ps1 -CertificateThumbprint $thumbprint -TimestampServer $timestamp
```

ビルドは [署名ツール](../tools/Sign-SumiGuardRelease.ps1) を呼び、一時コピーの ps1、psm1、psd1 に SHA-256 で Authenticode 署名する。ZIP の生成後、版と ZIP のハッシュを外側の install.ps1 に埋め込み、最後にこのファイルにも署名する。署名を指定したのに利用できない場合や検証に失敗した場合はビルドを中止する。指定時はタイムスタンプの有無も検査する。[Microsoft の署名コマンドの説明](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/set-authenticodesignature)を参照。

出力は `dist/<タグ>/` の次の3点。ZIP 自体に Authenticode 署名を付ける方式ではない。署名された導入スクリプトが ZIP 全体のハッシュを固定する。

| ファイル | 用途 |
|---|---|
| install.ps1 | 署名を確認して最初に実行する。リポジトリ内のテンプレートを配布しない。 |
| sumi-guard-v0.4.0-preview.zip | STOP 本体、導入・削除、CLI、モジュール、既定設定、VERSION、MIT の LICENSE。 |
| SHA256SUMS.txt | 最終版の ZIP と install.ps1 の SHA-256。ファイル名との間は半角空白2つ。 |

## 4. 公開手順と担当者の確認

1. ⑥で Docker と Windows 実機の確認を完了する。対象 SHA、OS、両 AI の版、署名とタイムスタンプ、更新・切り戻し結果を記録する。一般公開する3ファイルは確認したものをそのまま使い、再圧縮や署名の追加をしない。
2. 承認された SHA と VERSION に合わせて保護されたタグを作る。タグ用の release-package ジョブは Linux で未署名の候補だけを作成し、7日間保管する。Windows ジョブはタグ時に手動で必要な場合だけ起動する。月400分枠の残量を先に確認する。CI は署名も公開も行わない。
3. 署名済み3ファイルをバージョン別の永続ストレージ（GitLab Generic Package Registry など）へアップロードする。GitLab Releases に同じタグで各ファイルをリンクし、[直接ダウンロードのパス](https://docs.gitlab.com/user/project/releases/release_fields/) をそれぞれ `/install.ps1`、`/sumi-guard-v0.4.0-preview.zip`、`/SHA256SUMS.txt` とする。期限付きのジョブ成果物は使わない。
4. `https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.4.0-preview/downloads/` に各ファイル名を足した URL を、未ログインの端末から確認する。署名者、拇印、SHA-256、対応範囲、既知の制限、撤回時の案内先をノートに掲載する。非公開の脆弱性窓口が記入済みかも確認する。
5. 利用者へ [1行導入・版の指定・復元手順](60-install.md) を案内する。1行導入は Authenticode の Valid 判定までを自動化する。署名者の個別照合には手動手順を使う。証明書更新で拇印が変わった場合は新しい署名者を改めて案内する。

## 更新と撤回

`sumi update` は [GitLab の最新リリース API](https://docs.gitlab.com/api/releases/#get-the-latest-release) が返すタグをローカルの版と比較する。公開日時が最新の1件が対象。同じ番号では正式版を preview より新しく扱う。バックグラウンドでの問い合わせや自動導入は行わない。診断情報を送信しない。

重大な不具合があれば担当者が配布リンクを停止し、対象版、症状、利用停止と復元の手順を Releases と README で告知する。鍵の漏えいが疑われる場合は署名も止め、発行元に失効を依頼する。旧版に同じ問題がないことを確認してから切り戻し先を案内する。
