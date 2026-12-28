# 微信流（WeChatKB）× 在音闻网站（zaiyinwen.com）下载与在线更新契约

本文件为微信流 Mac（`arm64` / `x86_64`）、微信流 Windows（`x64`）与在音闻网站（`~/Code/zaiyinwen`，统一规范见 `docs/software-distribution.md`）三方共用的发布与更新接口契约。

## 1. 网站页面与固定下载直链（`~/Code/zaiyinwen`）

### 下载页与聚合页
- 聚合页：`https://zaiyinwen.com/apps/`（仅国内站展示，海外构建自动移除）
- 下载页：`https://zaiyinwen.com/apps/wechatkb/`
- 图标：`packages/site/public/app-icons/wechatkb.png`（来自 `macos/Resources/AppIcon.png`）
- 固定文件名下载直链（发版直接原子覆盖服务器原文件，页面无需随发版修改）：
  - macOS Apple Silicon：`https://zaiyinwen.com/releases/wechatkb/wechatkb-macos-arm64.dmg`
  - macOS Intel：`https://zaiyinwen.com/releases/wechatkb/wechatkb-macos-x86_64.dmg`
  - Windows 64 位：`https://zaiyinwen.com/releases/wechatkb/wechatkb-windows-x64-setup.exe`

### 服务器目录与通用 Nginx 路由
`~/Code/zaiyinwen/deploy/nginx-site.conf` 已提供通用路由（均关闭 `autoindex`、`Cache-Control: no-cache`、继承全站禁 `.zip`/`.tar`/`.gz` 规则，放行 `.dmg`/`.exe`/`.json`）：
- `location ^~ /releases/` → `/srv/zaiyinwen/releases/`（附加 `Content-Disposition: attachment`）
- `location ^~ /updates/` → `/srv/zaiyinwen/updates/`（`default_type application/octet-stream`）

## 2. 在线更新清单与包命名

- 服务器目录：
  - 固定直链目录：`/srv/zaiyinwen/releases/wechatkb/`
  - 在线更新目录：`/srv/zaiyinwen/updates/wechatkb/`
- 公网更新根地址：`https://zaiyinwen.com/updates/wechatkb/`
- 平台清单文件（固定文件名，最后原子替换）：
  - macOS Apple Silicon：`https://zaiyinwen.com/updates/wechatkb/darwin-arm64.json`
  - macOS Intel：`https://zaiyinwen.com/updates/wechatkb/darwin-x86_64.json`
  - Windows 64 位：`https://zaiyinwen.com/updates/wechatkb/windows-x86_64.json`
- 带版本号更新包文件名（与清单 `url` 一致，避免缓存串包）：
  - `wechatkb-<版本>-macos-arm64.dmg`
  - `wechatkb-<版本>-macos-x86_64.dmg`
  - `wechatkb-<版本>-windows-x64-setup.exe`

### 清单 JSON 格式

```json
{
  "version": "1.2.0",
  "build": 18,
  "notes": "新增在音闻官网在线升级功能",
  "pub_date": "2026-12-28T04:00:00.000Z",
  "url": "https://zaiyinwen.com/updates/wechatkb/wechatkb-1.2.0-macos-arm64.dmg",
  "sha256": "<64位小写SHA-256>",
  "size": 12345678,
  "download_page": "https://zaiyinwen.com/apps/wechatkb/"
}
```

字段约束：
- `version`（必填）：三段语义版本号，不带 `v` 前缀（如 `"1.2.0"`）；客户端解析时兼容前导 `v` / `V`。
- `build`（可选正整数）：构建号（对应 macOS `CFBundleVersion`）。
- `notes`（可选字符串）：本版更新说明（展示在更新弹窗）。
- `pub_date`（可选字符串）：ISO-8601 发布时间。
- `url`（必填）：更新包完整 HTTPS 地址，主机严格为 `zaiyinwen.com`（默认端口、无认证信息、无查询串），且路径位于 `/updates/wechatkb/` 下。
- `sha256`（必填）：64 位小写十六进制 SHA-256，客户端下载后强制流式校验。
- `size`（可选正整数）：安装包字节数。
- `download_page`（可选字符串）：官网下载页地址，仅允许 `zaiyinwen.com`，默认回落 `https://zaiyinwen.com/apps/wechatkb/`。

## 3. 客户端行为红线（Mac & Windows 统一）

- **触发时机**：仅在用户手动点击「检查更新…」时联网，绝不在启动时或后台自动联网，保持微信流日常纯本地离线定位。
- **主机白名单**：仅允许 HTTPS（默认 443 端口、无 userinfo）访问 `zaiyinwen.com`，逐跳拦截任何非 `zaiyinwen.com` 重定向。
- **网络策略**：国内服务器默认直连 `zaiyinwen.com`；仅在直连发生网络错误或超时时，自动回退通过系统代理重试一次。
- **校验与安装链**：
  - **macOS**：流式校验清单 `sha256` → 挂载 DMG 定位 `微信流.app` → `codesign --verify --deep --strict` → 核对 `TeamIdentifier=MZ9KV92QM2` → `spctl --assess --type execute` 校验 Apple 公证 → `ditto` 解压至临时目录 → 独立脱钩 `/bin/sh` 脚本等待旧进程退出、备份旧 App、`ditto` 替换（失败自动回滚）、`lsregister -f` 重建注册并拉起新版。
  - **Windows**：流式校验清单 `sha256`（不匹配或失败立刻删除临时文件）→ 校验通过后拉起独立进程运行 WiX `Setup.exe /passive /norestart`（安装包自身在 `InstallValidate` 前静默结束旧进程并启用 `REINSTALLMODE=amus`），安装成功后自动重启新版微信流。

## 4. 三阶段原子上传顺序（防半成品暴露）

目标主机默认 `DEPLOY_HOST=root@47.101.149.240`，Mac 端使用 `node macos/Scripts/upload-mac.mjs`，Windows 端使用 `node windows/scripts/upload-windows.mjs`：

1. **阶段 1（固定下载页包）**：上传到 `/srv/zaiyinwen/releases/wechatkb/wechatkb-<平台>.<ext>.upload-<sha12>` → 远端 `sha256sum --check` → `chmod 644` → `mv` 原子覆盖；
2. **阶段 2（带版本号更新包）**：上传到 `/srv/zaiyinwen/updates/wechatkb/wechatkb-<版本>-<平台>.<ext>.upload-<sha12>` → 远端 `sha256sum --check` → `chmod 644` → `mv` 原子落位；
3. **阶段 3（平台清单，严格排最后）**：上传并校验 `darwin-arm64.json` / `darwin-x86_64.json` / `windows-x86_64.json` → `mv` 原子替换（清单一换，客户端点「检查更新…」即可发现新版）。
4. **公网核对**：拉取已上线清单校验 `version` / `sha256`，并对固定直链与更新包发起 `HEAD` 核对 `200` 与 `Content-Length`。
