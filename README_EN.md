<div align="center">
  <img src="shared/Screenshots/app-icon-rounded.png" width="112" alt="WeChatKB app icon" />
  <h1>WeChatKB (微信流)</h1>
  <p>Export WeChat conversations to Markdown or hand them off to the AI CLI you already use.</p>
  <p><a href="https://github.com/tluo-github/WeChatKB/releases/tag/v1.1.1"><strong>Download v1.1.1</strong></a> · <a href="README.md">简体中文</a> · <a href="README_JA.md">日本語</a></p>
</div>

## What you can do

- Export conversations to Markdown with their images and attachments (without keeping the raw ZIP archive). Repeat exports for the same conversation merge into one deduplicated file.
- Collect large conversations in batches of up to 100 messages, then merge and export them together.
- Send a Markdown path and an optional scene prompt to the terminal running Codex, Claude Code, or agy. On macOS, the default is iTerm2, with Terminal as the fallback.

WeChatKB receives conversations you explicitly share. Markdown export works offline. AI processing follows the settings of your CLI and model service. Optional agent skills for downloading WeChat articles or Channels videos require internet access.

## Getting started

1. Download the DMG for your Mac and drag 微信流 into Applications.
2. Open WeChatKB and enable the destinations you want under Settings → Entries.
3. In WeChat for macOS 4.1.13 or later, select messages → Merge forward → Forward to other apps → choose a WeChatKB entry.

The default export folder is `~/Documents/微信流/` (`~/Documents/WeChatKB/` up to v1.0.3, migrated automatically). Each conversation has a Markdown file and an `attachments/` folder. Using automatic paste requires Accessibility permission.

## What’s new in v1.0.6

- **New “Hand Off to Haiyin” entry**: When Haiyin is installed, forwarding a WeChat chat to “Hand Off to Haiyin” exports just that batch as Markdown plus attachments and hands it, with the chat name, time range and senders, to Haiyin (`haiyin inbox`). Haiyin decides the skill, the working folder, the opening message, and brings the session to the front.
- **Skill picker modes**: Settings → Entries → Hand Off to Haiyin chooses which AI Haiyin opens (Claude Code by default) and when Haiyin shows its skill picker: Never / New Chats Only (default) / Every Time. The confirmation says which skill was used and whether it was remembered, picked, or left to the AI.
- **Knowledge base copy every time**: The chat (with the original WeChat export) is always saved to `~/Documents/微信流` first, then handed to Haiyin. If Haiyin is missing, fails, or does not answer within 15 seconds, the `.md` path goes to the clipboard, with Haiyin’s reason in the notice.
- **Codex / Claude Code / agy entries are back to plain terminal paste**: they no longer go through Haiyin.

## What’s new in v1.0.4

- **The export folder is now called 微信流**: the default moves from `~/Documents/WeChatKB/` to `~/Documents/微信流/`, matching the app's name.
- **Existing exports move automatically**: on the first export after upgrading, a default `WeChatKB` folder is renamed to `微信流` and a link is left under the old name, so previously copied paths keep working. Custom folders are never touched, and if both folders already exist nothing is moved or merged.

## Downloads

| Platform | Package |
| --- | --- |
| macOS 13+ on Apple Silicon | `WeChatKB-1.1.1-arm64.dmg` or `.zip` |
| macOS 13+ on Intel | `WeChatKB-1.1.1-x86_64.dmg` or `.zip` |
| Windows 10/11 x64 | `WeChatKB-1.1.1-win-x64-Setup.exe` |

The macOS packages are Developer ID signed and Apple notarized. On Windows, run `Setup.exe`; it registers the WeChat share entry for you. The installer is self-signed, so it asks for administrator approval to import its certificate and Windows may warn about an unknown publisher. [Downloads and SHA-256 checksums](https://github.com/tluo-github/WeChatKB/releases/tag/v1.1.1)

[Build instructions](README.md#从源码构建) · [MIT + No Capture License (MITNC-1.1)](LICENSE) · [Upstream WeChatBridge](https://github.com/freestylefly/WeChatBridge)
