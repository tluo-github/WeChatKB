<div align="center">
  <img src="shared/Screenshots/app-icon-rounded.png" width="112" alt="WeChatKB のアプリアイコン" />
  <h1>WeChatKB（微信流）</h1>
  <p>WeChat のチャットを Markdown に書き出し、普段使っている AI CLI に渡せます。</p>
  <p><a href="https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.6"><strong>v1.0.6 をダウンロード</strong></a> · <a href="README.md">简体中文</a> · <a href="README_EN.md">English</a></p>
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

既定の保存先は `~/Documents/微信流/` です（v1.0.3 以前は `~/Documents/WeChatKB/`、自動で移行されます）。チャットごとのフォルダーに Markdown ファイル、`attachments/`、`archives/` を作成します。自動貼り付けにはアクセシビリティ権限が必要です。

## v1.0.6 の変更点

- **新しい「Haiyin で処理」項目**：Haiyin が入っている Mac では、WeChat から「Haiyin で処理」へ転送すると、今回のチャットだけを Markdown と添付ファイルに書き出し、チャット名・期間・送信者とともに Haiyin（`desk-cli inbox`）へ渡します。使うスキル、作業フォルダ、最初のメッセージ、前面への切り替えはすべて Haiyin が決めます。
- **スキル選択パネルの 3 段階**：設定 → 入口 →「Haiyin で処理」で、Haiyin が開く AI（既定は Claude Code）と、パネルを「出さない／新しいチャットだけ（既定）／毎回」から選べます。転送後の通知に使ったスキルと、その決まり方（チャットごとの記憶・手動選択・AI 任せ）が表示されます。
- **ナレッジベースにも毎回保存**：チャット（元の WeChat 書き出しファイルを含む）を毎回 `~/Documents/微信流` に保存してから Haiyin に渡します。Haiyin が見つからない、失敗した、15 秒以内に応答しない場合は `.md` のパスをクリップボードに入れ、Haiyin が返した理由を表示します。
- **Codex / Claude Code / agy への転送は従来の貼り付けに戻りました**：Haiyin は経由しません。

## v1.0.4 の変更点

- **保存先フォルダー名を「微信流」に変更**：既定の保存先が `~/Documents/WeChatKB/` から `~/Documents/微信流/` になり、アプリ名と同じになりました。
- **既存データは自動で移動**：アップデート後の最初の書き出し時に、既定の `WeChatKB` フォルダーを `微信流` に名前変更し、旧名にはリンクを残すため、以前コピーしたパスもそのまま開けます。独自のフォルダーは変更せず、両方のフォルダーがある場合は移動も統合もしません。

## ダウンロード

| プラットフォーム | パッケージ |
| --- | --- |
| macOS 13 以降、Apple Silicon | `WeChatKB-1.0.6-arm64.dmg` または `.zip` |
| macOS 13 以降、Intel | `WeChatKB-1.0.6-x86_64.dmg` または `.zip` |
| Windows 10/11 x64 | `WeChatKB-1.0.6-win-x64.zip` |

macOS 版は Developer ID で署名され、Apple の公証を受けています。Windows 版は ZIP を固定フォルダーに展開して `WeChatBridge.Windows.exe` を起動します。WeChat の共有メニューを使う場合は、付属の `Register-ShareTarget.ps1` を PowerShell で実行し、証明書と共有先の登録手順に従ってください。 [ダウンロードと SHA-256 チェックサム](https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.6)

[ビルド手順](README.md#从源码构建) · [MIT ライセンス](LICENSE) · [元のプロジェクト WeChatBridge](https://github.com/freestylefly/WeChatBridge)
