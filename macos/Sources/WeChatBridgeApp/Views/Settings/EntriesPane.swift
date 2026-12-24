import AppKit
import UniformTypeIdentifiers
import WeChatBridgeCore
import SwiftUI

/// What the Share menu offers, and the switches that decide which of it shows.
struct EntriesPane: View {
    @ObservedObject var targets: ForwardTargets
    @ObservedObject var preferences: Preferences
    @StateObject private var probe = ShareEntryProbe()
    @State private var configuration: EntryConfiguration?
    @State private var redPacketBillData: WeChatPayBillStoreData = WeChatRedPacketStore().load()
    @State private var redPacketBackfillMessage: String?
    @State private var redPacketBackfillIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            Text(L10n.text("选择要出现在微信「转发到其他应用」里的操作。"))
                .font(Typo.paneBody)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460, alignment: .leading)

            ShareEntryList(
                probe: probe,
                compactDetails: true,
                folderPath: preferences.folderDeliveryPath,
                cliTerminalName: resolvedCLITerminalName,
                haiyinAvailable: isHaiyinAvailable,
                customTargetCount: targets.targets.count
            ) { action in
                switch action {
                case .folder: configuration = .folder
                case .codex, .claudeCode, .agy: configuration = .cli
                case .haiyin: configuration = .haiyin
                case .custom: configuration = .custom
                default: break
                }
            }

            Button {
                LoginItem.openExtensionsSettings()
            } label: {
                Label(L10n.text("入口没有出现在微信菜单里？"), systemImage: "questionmark.circle")
                    .font(Typo.paneCaption)
                    .foregroundStyle(Theme.systemBlue)
            }
            .buttonStyle(PlainPressButtonStyle(staticFeedback: true))
            .accessibilityIdentifier("entries.system-settings")
        }
        .sheet(item: $configuration) { item in
            VStack(alignment: .leading, spacing: Space.xl) {
                HStack {
                    Text(item.title)
                        .font(Typo.paneTitle)
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: Space.l)
                    Button(L10n.text("完成")) { configuration = nil }
                        .buttonStyle(SettingsActionButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }

                switch item {
                case .folder:
                    folderSettings
                case .cli:
                    cliSettings
                case .haiyin:
                    haiyinSettings
                case .custom:
                    ForwardTargetList(targets: targets)
                }
            }
            .padding(Space.xl)
            .frame(width: 560)
            .frame(minHeight: 220, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { probe.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            probe.refresh()
        }
    }

    private var isHaiyinAvailable: Bool {
        HaiyinRunner().isAvailable
    }

    private var resolvedCLITerminalName: String {
        let configured = preferences.cliTerminalBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configured.isEmpty {
            let app = InstalledApp.lookup(configured)
            return app.name ?? configured
        }
        if InstalledApp.lookup("com.googlecode.iterm2").isInstalled {
            return InstalledApp.lookup("com.googlecode.iterm2").name ?? "iTerm2"
        }
        return InstalledApp.lookup("com.apple.Terminal").name ?? "Terminal"
    }

    private var folderSettings: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(spacing: 0) {
                SettingRow(
                    title: L10n.text("知识库目录"),
                    detail: URL(
                        fileURLWithPath: preferences.folderDeliveryPath,
                        isDirectory: true
                    ).lastPathComponent,
                    alignment: .center
                ) {
                    HStack(spacing: Space.s) {
                        Button(L10n.text("在 Finder 中显示")) {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: preferences.folderDeliveryPath, isDirectory: true)
                            ])
                        }
                        .buttonStyle(SettingsActionButtonStyle())
                        Button(L10n.text("选择文件夹…")) { chooseDeliveryFolder() }
                            .buttonStyle(SettingsActionButtonStyle())
                    }
                }
                .padding(Space.m)

                Rectangle()
                    .fill(Theme.stroke)
                    .frame(height: Stroke.hairline)
                    .padding(.leading, Space.m)

                SettingRow(
                    title: L10n.text("子文件夹"),
                    detail: L10n.text("按聊天名归档为独立目录，含 Markdown 与 attachments。"),
                    alignment: .center
                ) {
                    TextField(L10n.text("子文件夹"), text: $preferences.folderDeliverySubfolder)
                        .textFieldStyle(SettingsTextFieldStyle())
                        .frame(width: SettingsControlMetrics.actionWidth)
                }
                .padding(Space.m)

                Rectangle()
                    .fill(Theme.stroke)
                    .frame(height: Stroke.hairline)
                    .padding(.leading, Space.m)

                SettingRow(
                    title: L10n.text("每次导出前确认会话名"),
                    detail: L10n.text("导出到知识库或到海印处理前弹窗核对会话名，按回车直接导出，关闭则静默落盘。"),
                    alignment: .center
                ) {
                    Toggle(L10n.text("每次导出前确认会话名"), isOn: $preferences.confirmChatNameBeforeExport)
                        .toggleStyle(SwitchToggleStyle())
                        .labelsHidden()
                }
                .padding(Space.m)

                Rectangle()
                    .fill(Theme.stroke)
                    .frame(height: Stroke.hairline)
                    .padding(.leading, Space.m)

                SettingRow(
                    title: L10n.text("微信账单补全红包金额"),
                    detail: redPacketBillSummary,
                    alignment: .center
                ) {
                    HStack(spacing: Space.s) {
                        Button(L10n.text("导入微信账单…")) { importWeChatPayBill() }
                            .buttonStyle(SettingsActionButtonStyle())
                        if !redPacketBillData.entries.isEmpty {
                            Button(L10n.text("清空账单")) { clearWeChatPayBill() }
                                .buttonStyle(SettingsActionButtonStyle())
                        }
                    }
                }
                .padding(Space.m)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Theme.stroke, lineWidth: Stroke.hairline)
            )

            if let message = redPacketBackfillMessage {
                Notice(message, tone: redPacketBackfillIsError ? .bad : .info)
            }
        }
        .onAppear {
            redPacketBillData = WeChatRedPacketStore().load()
        }
    }

    private var cliSettings: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(spacing: 0) {
                SettingRow(
                    title: L10n.text("目标终端"),
                    detail: L10n.format("当前使用：%@（优先 iTerm2，未安装时回退终端）", resolvedCLITerminalName),
                    alignment: .center
                ) {
                    Picker(L10n.text("目标终端"), selection: $preferences.cliTerminalBundleIdentifier) {
                        Text(L10n.text("自动（优先 iTerm2）")).tag("")
                        ForEach(installedTerminalOptions, id: \.bundleIdentifier) { option in
                            Text(option.name).tag(option.bundleIdentifier)
                        }
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlMetrics.actionWidth)
                }
                .padding(Space.m)

                Rectangle()
                    .fill(Theme.stroke)
                    .frame(height: Stroke.hairline)
                    .padding(.leading, Space.m)

                SettingRow(
                    title: L10n.text("先导出为 Markdown"),
                    detail: L10n.text("转发到 Codex / Claude Code / agy 前先转为标准 Markdown 并粘贴 .md 路径。"),
                    alignment: .center
                ) {
                    Toggle(L10n.text("先导出为 Markdown"), isOn: $preferences.cliExportMarkdownBeforePaste)
                        .toggleStyle(SwitchToggleStyle())
                        .labelsHidden()
                }
                .padding(Space.m)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Theme.stroke, lineWidth: Stroke.hairline)
            )
        }
    }

    /// 「到海印处理」设置：技能、AI 和账号都改由海印收件面板每次选，这里只保留说明。
    private var haiyinSettings: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if isHaiyinAvailable {
                Notice(L10n.text("技能、AI 和账号都在海印收件面板里选；海印没接住时，内容会放进剪贴板。"))
            } else {
                Notice(L10n.text("没有检测到海印。装好海印（/Applications/海印.app）后这个入口才能用。"))
            }
        }
    }

    private var installedTerminalOptions: [(bundleIdentifier: String, name: String)] {
        let candidates = [
            "com.googlecode.iterm2",
            "com.apple.Terminal",
            "dev.warp.Warp-Stable",
            "com.mitchellh.ghostty",
            "net.kovidgoyal.kitty",
            "org.alacritty",
            "com.github.wez.wezterm",
            "com.openai.codex",
            "com.anthropic.claudefordesktop",
            "com.google.antigravity",
        ]
        var result: [(String, String)] = []
        for id in candidates {
            let app = InstalledApp.lookup(id)
            if let name = app.name {
                result.append((id, name))
            }
        }
        let configured = preferences.cliTerminalBundleIdentifier
        if !configured.isEmpty, !result.contains(where: { $0.0 == configured }) {
            let name = InstalledApp.lookup(configured).name ?? configured
            result.append((configured, name))
        }
        return result
    }

    private func chooseDeliveryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.text("选择目标文件夹")
        panel.directoryURL = URL(
            fileURLWithPath: preferences.folderDeliveryPath,
            isDirectory: true
        )
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        preferences.folderDeliveryPath = folder.path
    }

    private var redPacketBillSummary: String {
        if redPacketBillData.entries.isEmpty {
            return L10n.text("导入手机微信导出的账单（.xlsx / .csv），自动补全导出 Markdown 中的红包金额。")
        }
        if let nickname = redPacketBillData.accountNickname, !nickname.isEmpty {
            return L10n.format("已导入 %d 笔红包记录（账号：%@），导出新聊天时自动补全。", redPacketBillData.entries.count, nickname)
        }
        return L10n.format("已导入 %d 笔红包记录，导出新聊天时自动补全。", redPacketBillData.entries.count)
    }

    private func importWeChatPayBill() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("导入账单")
        var allowed: [UTType] = [.commaSeparatedText]
        if let xlsx = UTType(filenameExtension: "xlsx") {
            allowed.insert(xlsx, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, let billURL = panel.url else { return }
        let store = WeChatRedPacketStore()
        do {
            let result = try store.importFile(at: billURL)
            redPacketBillData = result.merged
            let root = KnowledgeDelivery.rootDirectory(
                folderPath: preferences.folderDeliveryPath,
                subfolder: preferences.folderDeliverySubfolder
            )
            let summary = RedPacketBackfill.backfillDirectories([root], billData: result.merged)
            redPacketBackfillIsError = false
            if summary.matchedMessages > 0 {
                redPacketBackfillMessage = L10n.format(
                    "已匹配 %d 条红包金额，更新 %d 篇笔记（账单共 %d 笔红包）。",
                    summary.matchedMessages,
                    summary.updatedFiles,
                    result.parsed.entries.count
                )
            } else if summary.alreadyFilledMessages > 0 {
                redPacketBackfillMessage = L10n.format(
                    "扫描 %d 篇笔记，%d 条红包已有金额，无需重复写入。",
                    summary.scannedFiles,
                    summary.alreadyFilledMessages
                )
            } else {
                redPacketBackfillMessage = L10n.format(
                    "已导入 %d 笔红包账单；扫描 %d 篇笔记，暂未找到可匹配的新红包。",
                    result.parsed.entries.count,
                    summary.scannedFiles
                )
            }
        } catch {
            redPacketBackfillIsError = true
            redPacketBackfillMessage = L10n.format("导入账单失败：%@", error.localizedDescription)
        }
    }

    private func clearWeChatPayBill() {
        WeChatRedPacketStore().clear()
        redPacketBillData = WeChatPayBillStoreData()
        redPacketBackfillIsError = false
        redPacketBackfillMessage = L10n.text("已清空本地红包账单缓存。")
    }
}

private enum EntryConfiguration: String, Identifiable {
    case folder
    case cli
    case haiyin
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .folder: L10n.text("Markdown 知识库设置")
        case .cli: L10n.text("终端 CLI 转发设置")
        case .haiyin: L10n.text("「到海印处理」设置")
        case .custom: L10n.text("「发送到自定义」的应用")
        }
    }
}
