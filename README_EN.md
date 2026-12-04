<div align="center">
  <img src="shared/Screenshots/app-icon-rounded.png" width="112" alt="WeChatKB app icon" />
  <h1>WeChatKB (微信流)</h1>
  <p>Export WeChat conversations to Markdown or hand them off to the AI CLI you already use.</p>
  <p><a href="https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.2"><strong>Download v1.0.2</strong></a> · <a href="README.md">简体中文</a> · <a href="README_JA.md">日本語</a></p>
</div>

## What you can do

- Export conversations to Markdown with their images, attachments, and original ZIP archives. Repeat exports for the same conversation merge into one deduplicated file.
- Collect large conversations in batches of up to 100 messages, then merge and export them together.
- Send a Markdown path and an optional scene prompt to the terminal running Codex, Claude Code, or agy. On macOS, the default is iTerm2, with Terminal as the fallback.

WeChatKB receives conversations you explicitly share. Markdown export works offline. AI processing follows the settings of your CLI and model service. Optional agent skills for downloading WeChat articles or Channels videos require internet access.

## Getting started

1. Download the DMG for your Mac and drag 微信流 into Applications.
2. Open WeChatKB and enable the destinations you want under Settings → Entries.
3. In WeChat for macOS 4.1.13 or later, select messages → Merge forward → Forward to other apps → choose a WeChatKB entry.

The default export folder is `~/Documents/WeChatKB/`. Each conversation has a Markdown file, an `attachments/` folder, and an `archives/` folder. Using automatic paste requires Accessibility permission.

## What’s new in v1.0.2

- The macOS scene picker is wider, with clearer scene summaries and selection states. The scene and target pickers can be dragged, and their content no longer clips.
- Remove individual chat records or clear all records and their scene bindings from Settings → Scenes. Exported files stay in the knowledge base directory.
- The Channels video skill handles long titles, caches link resolution, and retries expired cached URLs.

<img src="docs/screenshots/05-scene-picker.png" width="360" alt="The redesigned scene picker" />

## Downloads

| Platform | Package |
| --- | --- |
| macOS 13+ on Apple Silicon | `WeChatKB-1.0.2-arm64.dmg` or `.zip` |
| macOS 13+ on Intel | `WeChatKB-1.0.2-x86_64.dmg` or `.zip` |
| Windows 10/11 x64 | `WeChatKB-1.0.2-win-x64.zip` |

The macOS packages are Developer ID signed and Apple notarized. On Windows, extract the portable ZIP to a fixed folder and run `WeChatBridge.Windows.exe`. To add a WeChat share entry, run the included `Register-ShareTarget.ps1` in PowerShell and follow its certificate and registration prompts. [Downloads and SHA-256 checksums](https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.2)

[Build instructions](README.md#从源码构建) · [MIT License](LICENSE) · [Upstream WeChatBridge](https://github.com/freestylefly/WeChatBridge)
