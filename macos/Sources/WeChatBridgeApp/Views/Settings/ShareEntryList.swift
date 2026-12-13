import WeChatBridgeCore
import SwiftUI

/// The Share-menu entries, one switch each.
struct ShareEntryList: View {
    @ObservedObject var probe: ShareEntryProbe
    var spacing: CGFloat = Space.l
    var carded = true
    var compactDetails = false
    var folderPath = ""
    var cliTerminalName = "iTerm2"
    var haiyinAvailable = false
    var haiyinAgentName = "Claude Code"
    var customTargetCount = 0
    var configure: ((ShareAction) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if carded {
                VStack(spacing: 0) {
                    ForEach(ShareAction.allCases, id: \.self) { action in
                        row(action)
                        if action != ShareAction.allCases.last {
                            Rectangle()
                                .fill(Theme.stroke)
                                .frame(height: Stroke.hairline)
                                .padding(.leading, 50)
                        }
                    }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(Theme.stroke, lineWidth: Stroke.hairline)
                )
            } else {
                ForEach(ShareAction.allCases, id: \.self) { row($0) }
            }

            if probe.hasUnregisteredEntry {
                Notice(L10n.text("WeChatBridge 需要安装在「应用程序」文件夹里，系统才会登记这些入口。"))
            }
        }
        .alert(L10n.text("未安装"), isPresented: Binding(
            get: { probe.enablingFailure != nil },
            set: { if !$0 { probe.enablingFailure = nil } }
        )) {
            Button(L10n.text("知道了"), role: .cancel) { probe.enablingFailure = nil }
        } message: {
            Text(probe.enablingFailure ?? "")
        }
    }

    private func row(_ action: ShareAction) -> some View {
        HStack(alignment: .center, spacing: Space.m) {
            entryIcon(action)

            VStack(alignment: .leading, spacing: 3) {
                Text(action.entryTitle)
                    .font(Typo.rowTitle)
                    .foregroundStyle(Theme.ink)
                Text(detail(for: action))
                    .font(Typo.paneCaption)
                    .foregroundStyle(detailIsWarning(for: action) ? Theme.warning : Theme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: Space.m)

            HStack(spacing: Space.s) {
                if compactDetails,
                   let configure,
                   action == .folder || action.isCLIAgent || action == .haiyin || action == .custom {
                    Button(action == .custom ? L10n.text("管理…") : L10n.text("设置…")) {
                        configure(action)
                    }
                    .buttonStyle(SettingsActionButtonStyle())
                }
                control(for: action)
            }
        }
        .padding(.horizontal, carded ? Space.m : 0)
        .frame(minHeight: carded ? 42 : nil)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func entryIcon(_ action: ShareAction) -> some View {
        if let logo = Self.bundledLogo(for: action) {
            Image(nsImage: logo)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
                .frame(width: 28)
                .accessibilityHidden(true)
        } else {
            Image(systemName: Self.symbol(for: action))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 28, height: 28)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func control(for action: ShareAction) -> some View {
        if probe.state(of: action) == nil {
            ProgressView()
                .controlSize(.small)
                .frame(width: Self.switchWidth)
        } else if probe.state(of: action) == .unregistered {
            HStack(spacing: Space.s) {
                StatusPill(text: L10n.text("未注册"), tone: .neutral)
                entrySwitch(action)
                    .disabled(true)
            }
        } else {
            entrySwitch(action)
        }
    }

    private func entrySwitch(_ action: ShareAction) -> some View {
        Toggle(isOn: Binding(
            get: { probe.isOn(action) },
            set: { probe.setEnabled($0, for: action) }
        )) {
            Text(action.entryTitle)
        }
        .toggleStyle(SwitchToggleStyle())
        .labelsHidden()
        .frame(width: Self.switchWidth)
    }

    private static let switchWidth = SwitchToggleStyle.width

    private static func bundledLogo(for action: ShareAction) -> NSImage? {
        let file: String
        switch action {
        case .codex: file = "04-chatgpt.png"
        case .claudeCode: file = "03-claude.png"
        case .haiyin: file = "08-haiyin.png"
        case .folder, .collect, .agy, .clipboard, .custom: return nil
        }
        guard let url = Bundle.main.url(
            forResource: file,
            withExtension: nil,
            subdirectory: "AppLogos"
        ) else { return nil }
        return NSImage(contentsOf: url)
    }

    static func symbol(for action: ShareAction) -> String {
        switch action {
        case .folder: "doc.text"
        case .collect: "tray.and.arrow.down"
        case .codex, .claudeCode, .agy: "terminal"
        case .haiyin: "water.waves"
        case .clipboard: "doc.on.clipboard"
        case .custom: "paperplane.circle"
        }
    }

    private func detail(for action: ShareAction) -> String {
        if compactDetails {
            switch action {
            case .folder:
                return URL(fileURLWithPath: folderPath, isDirectory: true).lastPathComponent
            case .collect:
                return L10n.text("多次分享，收齐后一起导出或发送")
            case .codex, .claudeCode, .agy:
                return L10n.format("通过 %@ 粘贴 Markdown 路径", cliTerminalName)
            case .haiyin:
                return haiyinAvailable
                    ? L10n.format("海印自动选技能，开 %@ 处理", haiyinAgentName)
                    : L10n.text("未检测到海印")
            case .clipboard:
                return L10n.text("只复制，不自动粘贴")
            case .custom:
                return customTargetCount == 0
                    ? L10n.text("未添加应用")
                    : L10n.format("%d 个应用", customTargetCount)
            }
        }

        switch action {
        case .folder: return L10n.text("把聊天记录转成标准 Markdown 与附件，按聊天名归档到知识库。")
        case .collect: return L10n.text("超过 100 条分批收集，收齐后一次导出 Markdown 或发给 CLI。")
        case .codex: return L10n.text("导出 Markdown 后激活 iTerm2/终端并粘贴路径，方便 Codex 读取。")
        case .claudeCode: return L10n.text("导出 Markdown 后激活 iTerm2/终端并粘贴路径，方便 Claude Code 读取。")
        case .agy: return L10n.text("导出 Markdown 后激活 iTerm2/终端并粘贴路径，方便 agy 读取。")
        case .haiyin: return L10n.text("把聊天交给海印：自动挑技能，在技能声明的目录新开 AI 会话。")
        case .clipboard: return L10n.text("只放进剪贴板，去哪儿按 ⌘V 由你决定。")
        case .custom: return L10n.text("转发时从你自己的清单里挑一个 App 或终端，激活它并粘贴。")
        }
    }

    private func detailIsWarning(for action: ShareAction) -> Bool {
        guard compactDetails else { return false }
        switch action {
        case .custom:
            return customTargetCount == 0
        case .haiyin:
            return !haiyinAvailable
        case .folder, .collect, .codex, .claudeCode, .agy, .clipboard:
            return false
        }
    }
}
