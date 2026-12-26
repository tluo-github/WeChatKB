<div align="center">
  <img src="shared/Screenshots/app-icon-rounded.png" width="112" alt="微信流图标" />
  <h1>WeChatKB（微信流）</h1>
  <p><strong>把微信聊天记录导出成 Markdown，或交给你正在用的 AI CLI</strong></p>
  <p>在微信里多选消息并合并转发。微信流会按聊天名归档，保留图片和附件，也能把 Markdown 路径和场景提示词送到 Codex、Claude Code 或 agy 所在的终端。</p>
  <p>
    <a href="https://github.com/tluo-github/WeChatKB/releases/tag/v1.1.1"><strong>下载 v1.1.1</strong></a> ·
    <a href="#界面预览">界面预览</a> ·
    <a href="#导出目录结构">目录结构</a> ·
    <a href="README_EN.md">English</a> ·
    <a href="README_JA.md">日本語</a>
  </p>
</div>

## 三步开始

1. 在 [GitHub Releases](https://github.com/tluo-github/WeChatKB/releases/tag/v1.1.1) 下载对应架构的 DMG，把「微信流」拖入「应用程序」。
2. 打开微信流，在「设置 → 入口」启用需要的入口，例如「导出 Markdown」或「发给 Codex」。
3. 在 macOS 微信（4.1.13 或以上）中多选消息 →「合并转发」→「转发到其他应用」，选择你刚启用的入口。

一次选不完时，用「分批收集到微信流」分批添加，每批最多 100 条。收齐后可以一次合并、去重，再导出 Markdown 或发给 CLI。

## v1.1.1 更新

- **补全红包金额**：导入微信支付账单（`.xlsx` / `.csv`），自动补全 Markdown 里 `[微信红包]` 的金额，全程在本机处理。
- **Windows 改用安装包**：下载 `Setup.exe` 安装即可，自动注册微信分享入口；界面与 macOS 对齐，并修复了覆盖安装提示重启、升级后分享入口丢失的问题。

## v1.0.6 更新

- **新入口「到海印处理」**：本机装了海印时，在微信里转发给「到海印处理」，微信流只把这次的聊天导出成 Markdown + 附件，连同群名、时间范围、发送人交给海印（`haiyin inbox`）。用哪个技能、在哪个目录开会话、开场白怎么写、切到前台，全由海印决定。
- **技能面板三档**：设置 → 入口 →「到海印处理」里可选由海印开哪个 AI（默认 Claude Code），以及技能面板「从不弹 / 新群才弹（默认）/ 每次都弹」。转发后的提示会写明这次用的技能，以及是按群记住的、你点选的，还是让 AI 自己选。
- **知识库照常存一份，只交新增材料**：每次先把聊天解包成 `<聊天名>.md` 和 `attachments/` 存进 `~/Documents/微信流/<聊天名>/`（不再往 `archives/` 存原始 ZIP），再把 `<聊天名>.md` 和**这次新增的附件**交给海印（`--meta` 里的 `timeRange` / `messageCount` 也对应这次新增的那批）；海印没接住（未安装、出错或 15 秒没回应）时，`.md` 路径放进剪贴板，提示里带上海印给的原因。
- **「发给 Codex / Claude Code / agy」恢复原样**：不再经过海印，直接激活 iTerm2 / 终端粘贴。

## v1.0.4 更新

- **导出文件夹改名为「微信流」**：默认目录从 `~/Documents/WeChatKB/` 改为 `~/Documents/微信流/`，和 App 同名，在访达里一眼就能认出来。
- **老用户自动搬家，不丢数据**：升级后第一次导出时，如果你用的是默认位置，原来的 `WeChatKB` 文件夹会整体改名为 `微信流`，并在原处留一个同名替身（软链接），以前复制过的路径照样能打开。自定义过目录或子文件夹的用户不受影响；两个文件夹同时存在时不搬也不合并，继续写入原来的文件夹。

## 界面预览

<table>
  <tr>
    <th align="center" width="50%">场景模板与提示词</th>
    <th align="center" width="50%">转发时选择场景</th>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/03-scenes.png" alt="场景设置页，可查看和编辑内置场景提示词" /></td>
    <td align="center"><img src="docs/screenshots/05-scene-picker.png" width="360" alt="新版场景浮窗，可直接转发或选用日常摘要、项目周会等场景" /></td>
  </tr>
  <tr>
    <th align="center" width="50%">首次使用向导</th>
    <th align="center" width="50%">macOS 分享入口设置</th>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/04-onboarding.png" alt="首次设置向导与微信转发菜单预览" /></td>
    <td align="center"><img src="docs/screenshots/01-entries.png" alt="入口设置页，包含导出 Markdown、分批收集和 AI CLI 转发" /></td>
  </tr>
</table>

## macOS 的 7 个微信分享入口

| 入口 | 用途 |
| --- | --- |
| **导出 Markdown** | 按聊天名归档，保留图片和附件（不再保留原始 ZIP）。同一个聊天多次导出会增量合并、去重 |
| **分批收集到微信流** | 分多批添加消息，可核对每批的首尾，收齐后合并导出或发给终端 |
| **发给 Codex** | 导出 Markdown，把文件路径和选用的场景提示词交给目标终端 |
| **发给 Claude Code** | 导出 Markdown，把文件路径和选用的场景提示词交给目标终端 |
| **发给 agy** | 导出 Markdown，把文件路径和选用的场景提示词交给目标终端 |
| **复制到剪贴板** | 复制转发的文件，适合自行选择粘贴位置 |
| **发送到自定义** | 发给自行添加的 macOS 应用或终端 |

终端默认优先用 iTerm2，未安装时使用系统终端。辅助功能权限用于自动粘贴，也可以手动按 `⌘V`。可选的屏幕录制权限用于识别微信标题栏中的聊天名称。

微信流仅接收你主动合并转发的内容，Markdown 导出可以离线完成。CLI 如何处理你交给它的内容取决于所用模型和服务。公众号文章与视频号视频下载等可选技能由 Agent 执行，需要联网。

## 导出目录结构

默认写入 `~/Documents/微信流/`（1.0.3 及更早版本是 `~/Documents/WeChatKB/`，升级后自动迁移）。可以在「设置 → 入口 → 导出 Markdown」修改目录。

```text
微信流/
└── 产品讨论群/
    ├── 产品讨论群.md    # 带 YAML frontmatter，重复导出时合并去重
    └── attachments/    # 图片、PDF、视频与其他附件
```

Markdown 用相对路径引用附件，可以把整份目录搬到其他 Markdown 工具或知识库中使用。

## 下载与安装

| 平台 | v1.1.1 安装包 |
| --- | --- |
| **macOS 13+ · Apple Silicon（M 系列）** | `WeChatKB-1.1.1-arm64.dmg` 或 `.zip` |
| **macOS 13+ · Intel** | `WeChatKB-1.1.1-x86_64.dmg` 或 `.zip` |
| **Windows 10/11 · x64** | `WeChatKB-1.1.1-win-x64-Setup.exe` |

macOS 安装包使用 Developer ID 签名并通过 Apple 公证。Windows 直接运行 `Setup.exe`，会自动注册微信分享入口；安装包为自签名，安装时需要管理员同意导入随附证书，系统可能提示发布者未知。[下载及 SHA-256 校验文件](https://github.com/tluo-github/WeChatKB/releases/tag/v1.1.1)

## 从源码构建

macOS 构建需要 Xcode 16+ 和 Swift 6。默认构建同时支持 Apple Silicon 和 Intel 的 Universal 2 应用。

```bash
git clone https://github.com/tluo-github/WeChatKB.git
cd WeChatKB/macos
swift test
swift Scripts/check-localizations.swift
Scripts/check-release-config.sh
BUILD_NUMBER=5 CONFIG=release Scripts/make-app.sh
Scripts/make-dmg.sh "dist/微信流.app" "dist/WeChatKB-macOS13-Universal.dmg"
```

## 许可协议与致谢

本项目采用 [MIT + No Capture License (MITNC-1.1)](LICENSE)。感谢上游 [WeChatBridge](https://github.com/freestylefly/WeChatBridge) 和 [Dukou（渡口）](https://github.com/qzz0518/Dukou)。
