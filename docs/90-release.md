# SUMI Guard の配布手順

v0.10.0-preview は署名なしで配布し、導入用の1行に ZIP の SHA256 を固定します。一般公開時にコード署名証明書の取得を検討します。

## 候補を作る

1. VERSION と変更履歴を確認し、改行を変換していないクリーンな作業ツリーで Linux PowerShell 7.4 を使います。
2. `pwsh -NoProfile -File tools/Build-SumiGuardRelease.ps1 -UpdateDocuments` を実行します。既存の出力を上書きしないため、再生成には新しい `-OutputDirectory` を指定します。
3. dist/v0.10.0-preview の ZIP、SHA256SUMS.txt、install-command.txt、README.md、RELEASE-NOTES.md を確認します。スイッチを付けるとリポジトリの README と [版別ノート](release-notes-v0.10.0-preview.md) にも反映されます。これらは ZIP の外に置きます。配布内容を変更したら再生成してください。

## Linux でまとめて検査する

リポジトリ直下の PowerShell で Linux コンテナを使います。

```powershell
docker build -t sumi-guard-release-check -f docker/release-check/Dockerfile .; if ($LASTEXITCODE -eq 0) { docker run --rm --network none sumi-guard-release-check }
```

構文、静的解析、CI の合成試験と Linux 導入試験、ZIP と文書の照合、仮の HOME への導入から削除までを検査します。公開済み v0.9.0-preview の ZIP をイメージ作成時に固定ハッシュで照合し、ネットワークなしの一時ホームで競合の有無の両方の上書き更新を検査します。既存コーパス1,350件と未対応例の別測定も実行します。各試験の上限は300秒です。[既知の24本](../docker/release-check/known-linux.txt) は終了値1の場合だけ別枠にします。同じファイル内で失敗理由が変わると区別できません。時間切れや一覧外の失敗は不合格です。Windows 実機での署名状態、実行ポリシー、実際の AI フックは別途確認します。

## 公開前に確認すること

- タグと VERSION を合わせます。タグ CI は候補の作成だけを行います。公開担当者が対象コミット、日付、確認結果、既知の制限をノートに記入します。
- 検査済み ZIP と SHA256SUMS.txt を同じタグの GitLab Release に登録します。ZIP の direct_asset_path は `/sumi-guard-v0.10.0-preview.zip` とし、生成行の URL から取得した実物を再照合します。公開済みの ZIP の差し替えは禁止し、変更には新しい版を使います。
- 信頼できる別経路でも導入行とハッシュを共有します。行自体も改ざんされた場合、照合だけでは配布者の身元を確認できません。サーバーの一覧は補助資料です。導入行は不一致なら展開前に中止し、一時ファイルを片付けます。
- ZIP 内の install.ps1 は tools/Install-SumiGuardArchive.ps1 から作ります。リポジトリ直下の旧署名必須の install.ps1 はこの導入には使いません。更新と復旧は [導入手順](60-install.md) を参照してください。

## 署名する場合

自己署名は信頼を管理できる検証環境に限定し、一般配布には信頼された認証局のコード署名証明書を推奨します。Windows でビルドに `-CertificateThumbprint` と `-TimestampServer` を渡します。Sign-SumiGuardRelease.ps1 が同梱スクリプトを署名してから ZIP を作ります。署名後の実物から生成した導入行を使い、秘密鍵は配布しません。

導入時は Get-AuthenticodeSignature で ZIP 内の install.ps1 を調べます。署名版は Valid と指定した拇印の一致を要求します。署名なしの preview では NotSigned の場合だけ「この版は署名なし。SHA256 照合で確認済み」と表示します。署名エラー時に未署名扱いで続行しません。
