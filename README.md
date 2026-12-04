<div align="center">
  <img src="shared/Screenshots/app-icon-rounded.png" width="112" alt="WeChatKB（微信流）图标" />
  <h1>WeChatKB（微信流）</h1>
  <p><strong>纯本地离线 macOS 微信聊天记录导出与 AI CLI 转发工具</strong></p>
  <p>在微信「多选 → 合并转发 → 转发到其他应用」中，一键导出标准 Markdown 知识库（图片和附件原样保留、按聊天名归档），或直接把 Markdown 路径粘贴到 <strong>iTerm2</strong> 中的 <strong>Codex / Claude Code / agy</strong>。</p>

  <p>
    <a href="https://github.com/tluo-github/WeChatKB/releases"><img src="https://img.shields.io/badge/macOS%2013%2B-Apple%20Silicon%20%7C%20Intel-07C160?style=flat-square" alt="macOS 13+ Universal" /></a>
    <img src="https://img.shields.io/badge/100%25%20Offline-零联网不上传-16A34A?style=flat-square" alt="100% Offline" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT License" /></a>
  </p>

  <p>
    <a href="https://github.com/tluo-github/WeChatKB/releases"><strong>下载安装包 (DMG)</strong></a> ·
    <a href="#界面预览">界面预览</a> ·
    <a href="#导出目录结构">知识库目录结构</a> ·
    <a href="#从源码构建">从源码构建</a>
  </p>
</div>

---

## 核心特性

- **100% 纯本地离线，数据绝不出电脑**：已移除所有云端账号、联网技能、自动更新与第三方网络依赖；不读微信数据库、不解密、不注入微信进程，所有 Share Extension 在系统沙盒中无网络权限运行。
- **适配 macOS 13+（Apple Silicon 与 Intel）**：Universal 2 通用二进制（`arm64` + `x86_64`，`minos 13.0`），原生兼容 2017 款 Intel Mac（Ventura 13+）与最新 Apple Silicon Mac，并使用 Apple Developer ID 正式签名。
- **标准 Markdown 知识库归档**：一键导出标准 CommonMark Markdown，图片与附件原样解包保留、按聊天名独立目录归档、支持同聊天多次导出增量去重合并，方便 **Codex / Claude Code / agy** 及任意 RAG / 知识库工具直接阅读。
- **突破微信 100 条转发限制**：使用「分批收集到微信流」分多批收集，收齐后一键合并去重导出为同一篇 Markdown 或一次性发给终端 CLI。
- **面向终端 CLI（iTerm2）优化**：内置 `发给 Codex`、`发给 Claude Code`、`发给 agy` 入口，默认优先激活 **iTerm2**（未安装时回退系统终端），先自动导出标准 Markdown 知识库，再把 `.md` 路径与场景提示词直接粘贴进终端。

```mermaid
flowchart LR
    A[微信多选聊天记录] --> B[合并转发到其他应用]
    B --> C[微信流 WeChatKB]
    C --> D[导出 Markdown 知识库<br/>按聊天名归档 + 原样附件]
    C --> E[分批收集 >100 条<br/>收齐后合并去重]
    C --> F[iTerm2 / 终端 CLI<br/>Codex · Claude Code · agy]
```

## 界面预览

<table>
  <tr>
    <th align="center" width="50%">首次引导与微信转发菜单预览</th>
    <th align="center" width="50%">7 个精简本地分享入口</th>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/04-onboarding.png" alt="首次设置向导与微信转发菜单预览" /></td>
    <td align="center"><img src="docs/screenshots/01-entries.png" alt="入口设置页：导出 Markdown、分批收集、Codex、Claude Code、agy" /></td>
  </tr>
  <tr>
    <th align="center" width="50%">纯本地离线隐私状态</th>
    <th align="center" width="50%">场景提示词管理</th>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/02-general.png" alt="通用页：纯本地离线运行状态" /></td>
    <td align="center"><img src="docs/screenshots/03-scenes.png" alt="场景管理页：为不同群聊配置提示词" /></td>
  </tr>
</table>

## 内置 7 个微信分享入口

| 入口 | 行为说明 |
| --- | --- |
| **导出 Markdown** | 一键导出标准 Markdown + 解包图片附件 + 保留原始 ZIP，按聊天名归档并支持增量去重合并 |
| **分批收集到微信流** | 突破微信单次 100 条限制，分批收集并在浮条核对首尾消息，收齐后一次合并导出 Markdown 或发给 CLI |
| **发给 Codex** | 自动导出 Markdown，激活 iTerm2/终端并粘贴 `.md` 路径与场景提示词 |
| **发给 Claude Code** | 自动导出 Markdown，激活 iTerm2/终端并粘贴 `.md` 路径与场景提示词 |
| **发给 agy** | 自动导出 Markdown，激活 iTerm2/终端并粘贴 `.md` 路径与场景提示词 |
| **复制到剪贴板** | 直接写入剪贴板，不依赖辅助功能权限 |
| **发送到自定义** | 转发到你自定义的任意 macOS App 或终端（终端自动开启只粘贴文件路径） |

## 导出目录结构

默认导出到 `~/Documents/WeChatKB/`（可在「设置 → 入口 → 导出 Markdown → 设置…」修改任意目录）：

```text
WeChatKB/
└── 产品讨论群/
    ├── 产品讨论群.md          # 标准 Markdown（含 YAML frontmatter，同群多次导出自动去重追加）
    ├── attachments/          # 原样解包的图片、PDF、视频与文档附件
    └── archives/             # 微信导出的原始 ZIP 归档
```

导出的 Markdown 使用标准相对路径链接（如 `![photo.png](attachments/photo.png)`、`[report.pdf](attachments/report.pdf)`），不绑定特定笔记软件，Codex / Claude Code / agy 及各类知识库索引工具均可直接读取。

## 下载与安装

前往 [GitHub Releases](https://github.com/tluo-github/WeChatKB/releases) 按你的设备架构下载对应安装包：

| 平台与架构 | 安装包 | 说明 |
| --- | --- | --- |
| **macOS 13+ Apple Silicon（M1/M2/M3/M4）** | `WeChatKB-1.0.0-arm64.dmg` / `.zip` | Developer ID 正式签名，原生 arm64 |
| **macOS 13+ Intel（如 2017 款 Mac）** | `WeChatKB-1.0.0-x86_64.dmg` / `.zip` | Developer ID 正式签名，原生 x86_64 |
| **Windows 10/11（x64）** | `WeChatKB-1.0.0-win-x64.zip` | GitHub Actions 自动构建（自包含 .NET 运行时 + Sparse MSIX） |

### macOS 安装步骤
1. 下载对应架构的 DMG，双击打开并将「微信流」拖入 `Applications`（应用程序）文件夹。
2. 首次启动后，在「设置 → 入口」中开启需要的分享入口，并配置知识库目录与目标终端（默认优先 iTerm2）。
3. 在 macOS 微信（需要 **4.1.13 及以上**）中多选消息 →「合并转发」→「转发到其他应用」即可看到入口。

### Windows 安装步骤
1. 下载 `WeChatKB-1.0.0-win-x64.zip` 并解压到固定目录（例如 `C:\Apps\WeChatKB`）。
2. 首次使用如需注册微信分享入口，右键用 PowerShell 运行目录中的 `Register-ShareTarget.ps1`，再启动 `WeChatBridge.Windows.exe`。

> **权限说明**：
> - 仅使用「导出 Markdown」或「复制到剪贴板」无需授予任何系统权限。
> - 如需自动切到 iTerm2 并粘贴路径，请在「系统设置 → 隐私与安全性 → 辅助功能」中勾选「微信流」。
> - 如需自动识别微信标题栏中的群名，可按需开启「屏幕录制」权限（截图仅在内存中处理，不落盘）。

## 从源码构建

需要 Xcode 16+（支持 Swift 6），构建产物自动兼容 macOS 13+ Universal 2（`arm64` + `x86_64`）：

```bash
git clone https://github.com/tluo-github/WeChatKB.git
cd WeChatKB/macos
swift test
swift Scripts/check-localizations.swift
Scripts/check-release-config.sh
CONFIG=release Scripts/make-app.sh
Scripts/make-dmg.sh "dist/微信流.app" "dist/WeChatKB-macOS13-Universal.dmg"
```

## 开源许可与致谢

本项目采用 [MIT License](LICENSE) 开源。

感谢上游开源项目的贡献：
- [WeChatBridge](https://github.com/freestylefly/WeChatBridge)
- [Dukou（渡口）](https://github.com/qzz0518/Dukou)
