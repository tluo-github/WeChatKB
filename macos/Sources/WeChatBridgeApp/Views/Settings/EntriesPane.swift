import AppKit
import WeChatBridgeCore
import SwiftUI

/// What the Share menu offers, and the switches that decide which of it shows.
struct EntriesPane: View {
    @ObservedObject var targets: ForwardTargets
    @ObservedObject var preferences: Preferences
    @StateObject private var probe = ShareEntryProbe()
    @State private var configuration: EntryConfiguration?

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
                haiyinAgentName: preferences.haiyinAgent.displayName,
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
            .frame(width: 540)
            .frame(minHeight: 220, alignment: .topLeading)
        }
        .onAppear { probe.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            probe.refresh()
        }
    }

    private var isHaiyinAvailable: Bool {
        DeskCLIRunner().isAvailable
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
                detail: L10n.text("按聊天名归档为独立目录，含 Markdown、attachments 与 archives。"),
                alignment: .center
            ) {
                TextField(L10n.text("子文件夹"), text: $preferences.folderDeliverySubfolder)
                    .textFieldStyle(SettingsTextFieldStyle())
                    .frame(width: SettingsControlMetrics.actionWidth)
            }
            .padding(Space.m)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Theme.stroke, lineWidth: Stroke.hairline)
        )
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

    /// 「到海印处理」只有两样可调：开哪个 AI、要不要弹技能面板。技能本身在海印里维护。
    private var haiyinSettings: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(spacing: 0) {
                SettingRow(
                    title: L10n.text("由海印开哪个 AI"),
                    detail: L10n.text("海印在技能声明的工作目录里新开这个 AI 的会话。"),
                    alignment: .center
                ) {
                    Picker(L10n.text("由海印开哪个 AI"), selection: $preferences.haiyinAgent) {
                        ForEach(AgentID.allCases) { agent in
                            Text(agent.displayName).tag(agent)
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
                    title: L10n.text("技能面板"),
                    detail: haiyinPickingDetail,
                    alignment: .center
                ) {
                    Picker(L10n.text("技能面板"), selection: $preferences.haiyinSkillPicking) {
                        Text(L10n.text("从不弹")).tag(HaiyinSkillPicking.never)
                        Text(L10n.text("新群才弹")).tag(HaiyinSkillPicking.newChat)
                        Text(L10n.text("每次都弹")).tag(HaiyinSkillPicking.always)
                    }
                    .labelsHidden()
                    .frame(width: SettingsControlMetrics.actionWidth)
                }
                .padding(Space.m)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Theme.stroke, lineWidth: Stroke.hairline)
            )

            if isHaiyinAvailable {
                Notice(L10n.text("技能、群名记忆和收件记录都在海印的设置里管理；海印没接住时，内容会放进剪贴板。"))
            } else {
                Notice(L10n.text("没有检测到海印。装好海印（/Applications/海印.app）后这个入口才能用。"))
            }
        }
    }

    private var haiyinPickingDetail: String {
        switch preferences.haiyinSkillPicking {
        case .never: return L10n.text("不弹面板：按群记住的技能处理，没记过就让 AI 自己选。")
        case .newChat: return L10n.text("第一次转来的群弹面板点一下，以后自动沿用。")
        case .always: return L10n.text("每次都弹面板，让你点选技能。")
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
