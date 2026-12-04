<div align="center">
  <img src="shared/Screenshots/app-icon-rounded.png" width="112" alt="WeChatKB のアプリアイコン" />
  <h1>WeChatKB（微信流）</h1>
  <p>WeChat のチャットを Markdown に書き出し、普段使っている AI CLI に渡せます。</p>
  <p><a href="https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.2"><strong>v1.0.2 をダウンロード</strong></a> · <a href="README.md">简体中文</a> · <a href="README_EN.md">English</a></p>
</div>

## 主な機能

- チャットを Markdown に書き出し、画像、添付ファイル、元の ZIP を保存します。同じチャットの追加書き出しは重複を除いて既存のファイルにまとめます。
- 100 件ずつに分けてメッセージを集め、まとめて書き出せます。
- Codex、Claude Code、agy を使っているターミナルに、Markdown ファイルのパスと選択したシーンのプロンプトを渡せます。macOS では iTerm2 を優先し、未インストールの場合は標準のターミナルを使います。

WeChatKB は、ユーザーが共有した会話を受け取ります。Markdown の書き出しはオフラインで動作します。AI での処理は CLI とモデルサービスの設定に従います。公众号の記事や動画号の動画をダウンロードするオプションのスキルにはインターネット接続が必要です。

## 使い方

1. お使いの Mac に合った DMG を開き、「微信流」を「アプリケーション」にドラッグします。
2. アプリの設定を開き、共有メニューに表示したい項目を有効にします。
3. macOS 版 WeChat 4.1.13 以降でメッセージを複数選択し、まとめて転送してから「他のアプリに転送」で微信流の項目を選びます。

既定の保存先は `~/Documents/WeChatKB/` です。チャットごとのフォルダーに Markdown ファイル、`attachments/`、`archives/` を作成します。自動貼り付けにはアクセシビリティ権限が必要です。

## v1.0.2 の変更点

- macOS のシーン選択パネルを広げ、説明と選択状態を見やすくしました。シーンと転送先のパネルはドラッグで移動でき、内容が切れる問題も修正しました。
- 設定のシーン画面で、チャットの記録とシーンの割り当てを個別または一括で削除できます。書き出し済みのファイルは保存先に残ります。
- 動画号のダウンロードスキルで、長いタイトルのファイル名、解析結果のキャッシュ、期限切れリンクの再試行を改善しました。

<img src="docs/screenshots/05-scene-picker.png" width="360" alt="新しいシーン選択パネル" />

## ダウンロード

| プラットフォーム | パッケージ |
| --- | --- |
| macOS 13 以降、Apple Silicon | `WeChatKB-1.0.2-arm64.dmg` または `.zip` |
| macOS 13 以降、Intel | `WeChatKB-1.0.2-x86_64.dmg` または `.zip` |
| Windows 10/11 x64 | `WeChatKB-1.0.2-win-x64.zip` |

macOS 版は Developer ID で署名され、Apple の公証を受けています。Windows 版は ZIP を固定フォルダーに展開して `WeChatBridge.Windows.exe` を起動します。WeChat の共有メニューを使う場合は、付属の `Register-ShareTarget.ps1` を PowerShell で実行し、証明書と共有先の登録手順に従ってください。 [ダウンロードと SHA-256 チェックサム](https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.2)

[ビルド手順](README.md#从源码构建) · [MIT ライセンス](LICENSE) · [元のプロジェクト WeChatBridge](https://github.com/freestylefly/WeChatBridge)
