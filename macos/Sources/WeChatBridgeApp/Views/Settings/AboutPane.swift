import AppKit
import WeChatBridgeCore
import SwiftUI

/// The version out of the bundle. A plain `swift run` build has no Info.plist at
/// all, so both fields carry a placeholder rather than crashing the pane.
enum AppVersion {
    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    /// The same two values as numbers, for the update checker's comparison.
    static var components: [Int] {
        short.split(separator: ".").compactMap { Int($0) }
    }

    static var buildNumber: Int {
        Int(build) ?? 0
    }
}

struct AboutPane: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var showingLicenses = false
    @State private var hoveringLicenses = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            appHeader
            divider

            aboutSection(title: L10n.text("软件更新"), systemImage: "arrow.triangle.2.circlepath") {
                paragraph(L10n.text("仅在手动点击「检查更新…」时直连在音闻官网（zaiyinwen.com）查询新版；下载后会校验 SHA-256、签名与 Apple 公证。"))
                updateControls
            }
            .padding(.vertical, Space.xl)

            divider

            aboutSection(title: L10n.text("名字由来"), systemImage: "drop") {
                paragraph(L10n.text("微信里的聊天、图片、文件像水一样流进来，变成本机文件，可以存进知识库，也可以交给海印让 AI 处理。"))
            }
            .padding(.vertical, Space.xl)

            divider

            aboutSection(title: L10n.text("本地隐私保障"), systemImage: "lock.shield") {
                paragraph(L10n.text("日常使用纯本地离线运行，不包含云端账号或后台自动联网，聊天记录与附件只保存在本机；仅手动检查更新时连接在音闻官网。"))
            }
            .padding(.vertical, Space.xl)

            divider

            aboutSection(title: L10n.text("WeChatBridge 做什么"), systemImage: "info.circle") {
                paragraph(L10n.text("在微信的转发菜单里，将聊天记录一键导出为标准 Markdown 知识库，或转发到 iTerm2 中的 Codex、Claude Code、agy 等 CLI 工具。"))
            }
            .padding(.vertical, Space.xl)

            divider

            aboutSection(title: L10n.text("开源致谢"), systemImage: "heart") {
                paragraph(L10n.text("基于开源项目构建，感谢原作者的贡献。"))
                licenseButton
            }
            .padding(.vertical, Space.xl)

            divider

            Text(L10n.text("海印家族：海印 · 微信流 · 知量 · 总持（筹备中）"))
                .font(Typo.paneCaption)
                .foregroundStyle(Theme.inkSecondary)
                .padding(.top, Space.l)
        }
        .sheet(isPresented: $showingLicenses) {
            LicenseSheet()
        }
    }

    private var appHeader: some View {
        HStack(alignment: .top, spacing: 20) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 76, height: 76)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "微信流")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                StatusPill(text: L10n.format("版本 %@ (%@)", AppVersion.short, AppVersion.build))
                Text(L10n.text("让微信的内容，流向你需要的地方。"))
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .padding(.bottom, Space.xl)
    }

    private var updateControls: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.m) {
                Button(L10n.text("检查更新…")) {
                    Task { @MainActor in
                        await updater.check()
                    }
                }
                .buttonStyle(SettingsActionButtonStyle(primary: true, width: nil))
                .disabled(updater.isBusy)
                .accessibilityIdentifier("about.check-updates")

                Button(L10n.text("打开下载页")) {
                    NSWorkspace.shared.open(AppUpdater.defaultDownloadPageURL)
                }
                .buttonStyle(SettingsActionButtonStyle(width: nil))
                .accessibilityIdentifier("about.download-page")
            }

            if case .downloading(let progress) = updater.phase {
                VStack(alignment: .leading, spacing: 6) {
                    if let progress {
                        ProgressView(value: progress, total: 1.0)
                            .frame(maxWidth: 360)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    if let status = updater.statusText {
                        Text(status)
                            .font(Typo.paneCaption)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
            } else if let status = updater.statusText {
                HStack(spacing: Space.s) {
                    if updater.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(status)
                        .font(Typo.paneCaption)
                        .foregroundStyle(updaterStatusColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 620, alignment: .leading)
            }
        }
    }

    private var updaterStatusColor: Color {
        switch updater.phase {
        case .failed:
            return Theme.warning
        case .upToDate:
            return Theme.brandPrimary
        default:
            return Theme.inkSecondary
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.stroke)
            .frame(height: Stroke.hairline)
    }

    private var licenseButton: some View {
        Button {
            showingLicenses = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "doc.text")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary)
                Text(L10n.text("许可证与第三方声明"))
                    .font(Typo.paneBody)
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: Space.s)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, 10)
            .frame(maxWidth: 620, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(hoveringLicenses ? Theme.hover : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PlainPressButtonStyle(staticFeedback: true))
        .onHover { hoveringLicenses = $0 }
        .accessibilityIdentifier("about.licenses")
    }

    private func aboutSection<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 26, alignment: .leading)
                Text(title)
                    .font(.system(size: 17.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }

            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(.leading, 38)
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 620, alignment: .leading)
    }
}

private struct LicenseSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let documents = LicenseDocument.load()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            HStack {
                Text(L10n.text("许可证与第三方声明"))
                    .font(Typo.paneTitle)
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: Space.l)
                Button(L10n.text("完成")) { dismiss() }
                    .buttonStyle(SettingsActionButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }

            if documents.isEmpty {
                Text(L10n.text("当前构建未包含许可证文件。"))
                    .font(Typo.paneBody)
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.section) {
                        ForEach(documents) { document in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(document.title)
                                    .font(Typo.sectionLabel)
                                    .foregroundStyle(Theme.inkSecondary)

                                Rectangle()
                                    .fill(Theme.stroke)
                                    .frame(height: Stroke.hairline)

                                Text(document.body)
                                    .font(Typo.paneCaption)
                                    .foregroundStyle(Theme.inkSecondary)
                                    .lineSpacing(2)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.trailing, Space.s)
                }
                .compatDefaultScrollAnchorTop()
            }
        }
        .padding(Space.xl)
        .frame(width: 600, height: 500, alignment: .topLeading)
    }
}

private struct LicenseDocument: Identifiable {
    let id: String
    let title: String
    let body: String

    static func load() -> [LicenseDocument] {
        [
            document(
                id: "application",
                title: L10n.text("本应用许可"),
                resource: "LICENSE"
            ),
            document(
                id: "notices",
                title: L10n.text("第三方声明"),
                resource: "THIRD-PARTY-NOTICES",
                fileExtension: "md"
            )
        ].compactMap { $0 }
    }

    private static func document(
        id: String,
        title: String,
        resource: String,
        fileExtension: String? = nil,
        subdirectory: String? = nil
    ) -> LicenseDocument? {
        guard let url = Bundle.main.url(
            forResource: resource,
            withExtension: fileExtension,
            subdirectory: subdirectory
        ),
        let body = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return LicenseDocument(id: id, title: title, body: body)
    }
}
