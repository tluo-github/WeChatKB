<div align="center">
  <img src="shared/Screenshots/app-icon-rounded.png" width="112" alt="微信流图标" />
  <h1>WeChatKB（微信流）</h1>
  <p><strong>把微信聊天记录导出成 Markdown，或交给你正在用的 AI CLI</strong></p>
  <p>在微信里多选消息并合并转发。微信流会按聊天名归档，保留图片和附件，也能把 Markdown 路径和场景提示词送到 Codex、Claude Code 或 agy 所在的终端。</p>
  <p>
    <a href="https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.2"><strong>下载 v1.0.2</strong></a> ·
    <a href="#界面预览">界面预览</a> ·
    <a href="#导出目录结构">目录结构</a> ·
    <a href="README_EN.md">English</a> ·
    <a href="README_JA.md">日本語</a>
  </p>
</div>

## 三步开始

1. 在 [GitHub Releases](https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.2) 下载对应架构的 DMG，把「微信流」拖入「应用程序」。
2. 打开微信流，在「设置 → 入口」启用需要的入口，例如「导出 Markdown」或「发给 Codex」。
3. 在 macOS 微信（4.1.13 或以上）中多选消息 →「合并转发」→「转发到其他应用」，选择你刚启用的入口。

一次选不完时，用「分批收集到微信流」分批添加，每批最多 100 条。收齐后可以一次合并、去重，再导出 Markdown 或发给 CLI。

## v1.0.2 更新

- **场景浮窗**加宽了列表，场景说明和选中状态更容易看清。场景与自定义目标浮窗均可拖动，内容裁切问题已修复。
- **群聊记录**支持移除单条记录，或确认后清空列表及场景绑定。已导出的 Markdown 和附件保存在知识库目录中。
- **视频号视频下载技能**改进了多行长标题的文件命名、解析结果缓存和过期链接重试。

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
| **导出 Markdown** | 按聊天名归档，保留图片、附件和原始 ZIP。同一个聊天多次导出会增量合并、去重 |
| **分批收集到微信流** | 分多批添加消息，可核对每批的首尾，收齐后合并导出或发给终端 |
| **发给 Codex** | 导出 Markdown，把文件路径和选用的场景提示词交给目标终端 |
| **发给 Claude Code** | 导出 Markdown，把文件路径和选用的场景提示词交给目标终端 |
| **发给 agy** | 导出 Markdown，把文件路径和选用的场景提示词交给目标终端 |
| **复制到剪贴板** | 复制转发的文件，适合自行选择粘贴位置 |
| **发送到自定义** | 发给自行添加的 macOS 应用或终端 |

终端默认优先用 iTerm2，未安装时使用系统终端。辅助功能权限用于自动粘贴，也可以手动按 `⌘V`。可选的屏幕录制权限用于识别微信标题栏中的聊天名称。

微信流仅接收你主动合并转发的内容，Markdown 导出可以离线完成。CLI 如何处理你交给它的内容取决于所用模型和服务。公众号文章与视频号视频下载等可选技能由 Agent 执行，需要联网。

## 导出目录结构

默认写入 `~/Documents/WeChatKB/`。可以在「设置 → 入口 → 导出 Markdown」修改目录。

```text
WeChatKB/
└── 产品讨论群/
    ├── 产品讨论群.md    # 带 YAML frontmatter，重复导出时合并去重
    ├── attachments/    # 图片、PDF、视频与其他附件
    └── archives/       # 微信导出的原始 ZIP
```

Markdown 用相对路径引用附件，可以把整份目录搬到其他 Markdown 工具或知识库中使用。

## 下载与安装

| 平台 | v1.0.2 安装包 |
| --- | --- |
| **macOS 13+ · Apple Silicon（M 系列）** | `WeChatKB-1.0.2-arm64.dmg` 或 `.zip` |
| **macOS 13+ · Intel** | `WeChatKB-1.0.2-x86_64.dmg` 或 `.zip` |
| **Windows 10/11 · x64** | `WeChatKB-1.0.2-win-x64.zip` |

macOS 安装包使用 Developer ID 签名并通过 Apple 公证。Windows 便携包解压后运行 `WeChatBridge.Windows.exe`。需要微信分享入口时，在固定解压目录用 PowerShell 运行 `Register-ShareTarget.ps1`，按提示导入随包附带的证书并完成注册。[下载及 SHA-256 校验文件](https://github.com/tluo-github/WeChatKB/releases/tag/v1.0.2)

## 从源码构建

macOS 构建需要 Xcode 16+ 和 Swift 6。默认构建同时支持 Apple Silicon 和 Intel 的 Universal 2 应用。

```bash
git clone https://github.com/tluo-github/WeChatKB.git
cd WeChatKB/macos
swift test
swift Scripts/check-localizations.swift
Scripts/check-release-config.sh
BUILD_NUMBER=3 CONFIG=release Scripts/make-app.sh
Scripts/make-dmg.sh "dist/微信流.app" "dist/WeChatKB-macOS13-Universal.dmg"
```

## 开源许可与致谢

本项目采用 [MIT License](LICENSE)。感谢上游 [WeChatBridge](https://github.com/freestylefly/WeChatBridge) 和 [Dukou（渡口）](https://github.com/qzz0518/Dukou)。
