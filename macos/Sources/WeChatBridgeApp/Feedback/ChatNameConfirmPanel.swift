import AppKit
import SwiftUI
import WeChatBridgeCore

/// 导出到知识库 / 到海印处理落盘前弹出的轻巧会话名确认浮窗。
/// 默认焦点在顶部输入框且全选预填文字：直接按 Return 立刻确认导出，按 Esc 取消，
/// 点击下方已有聊天文件夹直接选中并确认归并进同一目录与同一份 `.md`。
@MainActor
final class ChatNameConfirmPanel {
    enum Answer: Equatable, Sendable {
        case confirmed(String)
        case cancelled
        case expired
    }

    struct Request: Sendable {
        let initialName: String
        let matchedAliasFrom: String?
        let destinationLabel: String
        let existingFolders: [KnowledgeBaseFolder]
    }

    static let visibleRows = 6
    static let rowHeight: CGFloat = 34
    static let rowSpacing: CGFloat = 3
    static let width: CGFloat = 352

    private var state: ChatNameConfirmState?
    private var window: ChatNameConfirmWindow?
    private var pending: CheckedContinuation<Answer, Never>?
    private var deadline: Task<Void, Never>?

    func confirm(
        _ request: Request,
        place: (NSSize) -> NSRect
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            present(request, place: place, continuation: continuation)
        }
    }

    /// 仅用于无交互界面预览截图：展示一个固定外观的浮窗但不启动超时。
    func showPreview(
        _ request: Request,
        appearance: NSAppearance?,
        origin: NSPoint? = nil
    ) -> NSPanel {
        let state = ChatNameConfirmState(request: request)
        self.state = state
        let window = makeWindow()
        window.appearance = appearance
        self.window = window
        let hosting = ToastHostingView(rootView: makeView(state: state))
        window.contentView = hosting

        let measured = FloatingCapsule.measure(hosting)
        let size = NSSize(
            width: Self.width,
            height: max(Self.height(rows: request.existingFolders.count), measured.height)
        )
        let frame: NSRect
        if let origin {
            frame = NSRect(origin: origin, size: size)
        } else {
            let visible = FloatingCapsule.visibleFrame
            frame = NSRect(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        }
        window.setFrame(FloatingCapsule.fitted(frame, to: hosting), display: true)
        hosting.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)
        hosting.layoutSubtreeIfNeeded()
        window.invalidateShadow()
        window.alphaValue = 1
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        return window
    }

    private func present(
        _ request: Request,
        place: (NSSize) -> NSRect,
        continuation: CheckedContinuation<Answer, Never>
    ) {
        if pending != nil { finish(.cancelled) }
        pending = continuation

        let state = ChatNameConfirmState(request: request)
        self.state = state

        let window = makeWindow()
        self.window = window
        let hosting = ToastHostingView(rootView: makeView(state: state))
        window.contentView = hosting

        let size = NSSize(
            width: Self.width,
            height: max(Self.height(rows: request.existingFolders.count), FloatingCapsule.measure(hosting).height)
        )
        let frame = FloatingCapsule.fitted(place(size), to: hosting)
        window.setFrame(frame, display: true)
        hosting.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)
        hosting.layoutSubtreeIfNeeded()
        window.invalidateShadow()
        window.alphaValue = Motion.systemReducesMotion ? 1 : 0
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        focusTextField(in: hosting)

        deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(BatchIntent.freshnessWindow * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finish(.expired)
        }

        guard !Motion.systemReducesMotion else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.panelIn
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    private func focusTextField(in root: NSView) {
        DispatchQueue.main.async { [weak self, weak root] in
            guard let self, let window = self.window, let root else { return }
            if let field = Self.findTextField(in: root) {
                window.makeFirstResponder(field)
                field.selectText(nil)
            }
        }
    }

    private static func findTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable {
            return field
        }
        for subview in view.subviews {
            if let found = findTextField(in: subview) {
                return found
            }
        }
        return nil
    }

    private static func height(rows: Int) -> CGFloat {
        let chrome: CGFloat = 216
        let listHeight = Self.listHeight(for: rows)
        return chrome + listHeight
    }

    static func listHeight(for totalFolders: Int) -> CGFloat {
        guard totalFolders > 0 else { return 44 }
        let visible = min(totalFolders, visibleRows)
        return rowHeight * CGFloat(visible) + rowSpacing * CGFloat(max(visible - 1, 0))
    }

    private func makeView(state: ChatNameConfirmState) -> ChatNameConfirmView {
        ChatNameConfirmView(
            state: state,
            onConfirm: { [weak self] in self?.confirmCurrent() },
            onPickFolder: { [weak self] folder in self?.finish(.confirmed(folder.name)) },
            onCancel: { [weak self] in self?.finish(.cancelled) }
        )
    }

    private func makeWindow() -> ChatNameConfirmWindow {
        let window = ChatNameConfirmWindow()
        window.onConfirm = { [weak self] in self?.confirmCurrent() }
        window.onCancel = { [weak self] in self?.finish(.cancelled) }
        window.onMove = { [weak self] delta in self?.state?.moveHighlight(by: delta) }
        return window
    }

    private func confirmCurrent() {
        guard let state else { return }
        if let highlighted = state.highlightedFolder {
            finish(.confirmed(highlighted.name))
            return
        }
        let trimmed = state.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        finish(.confirmed(trimmed))
    }

    private func finish(_ answer: Answer) {
        guard let continuation = pending else { return }
        pending = nil
        deadline?.cancel()
        deadline = nil
        state = nil
        close()
        continuation.resume(returning: answer)
    }

    private func close() {
        guard let window else { return }
        self.window = nil
        guard !Motion.systemReducesMotion else {
            window.close()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.toastOut
            window.animator().alphaValue = 0
        } completionHandler: {
            window.close()
        }
    }
}

@MainActor
final class ChatNameConfirmState: ObservableObject {
    let existingFolders: [KnowledgeBaseFolder]
    let matchedAliasFrom: String?
    let destinationLabel: String
    let fixedListHeight: CGFloat

    @Published var text: String
    /// 用户尚未动手修改预填内容前，列表显示全部最近文件夹（若有同名目录则置顶），
    /// 避免预填了一个新名或错名时下方列表空白而看不到可归并的目录；开始输入后立即实时过滤。
    @Published var isFiltering: Bool = false
    @Published var highlightedIndex: Int?

    init(request: ChatNameConfirmPanel.Request) {
        self.existingFolders = request.existingFolders
        self.matchedAliasFrom = request.matchedAliasFrom
        self.destinationLabel = request.destinationLabel
        self.text = request.initialName
        self.fixedListHeight = ChatNameConfirmPanel.listHeight(for: request.existingFolders.count)
    }

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var matchingExistingFolder: KnowledgeBaseFolder? {
        KnowledgeBaseFolders.matchingFolder(for: trimmedText, in: existingFolders)
    }

    var displayedFolders: [KnowledgeBaseFolder] {
        if isFiltering {
            return KnowledgeBaseFolders.filter(existingFolders, query: text)
        }
        guard let matched = matchingExistingFolder else {
            return existingFolders
        }
        // 未开始手动过滤时，若默认预填名正好命中某个已有文件夹，将其置顶方便一眼确认。
        var ordered: [KnowledgeBaseFolder] = [matched]
        ordered.append(contentsOf: existingFolders.filter { $0.id != matched.id })
        return ordered
    }

    var highlightedFolder: KnowledgeBaseFolder? {
        guard let index = highlightedIndex else { return nil }
        let folders = displayedFolders
        guard folders.indices.contains(index) else { return nil }
        return folders[index]
    }

    func updateText(_ newValue: String) {
        guard newValue != text else { return }
        text = newValue
        highlightedIndex = nil
        isFiltering = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func clearText() {
        text = ""
        highlightedIndex = nil
        isFiltering = false
    }

    func showAllFolders() {
        isFiltering = false
        highlightedIndex = nil
    }

    func moveHighlight(by delta: Int) {
        let count = displayedFolders.count
        guard count > 0 else {
            highlightedIndex = nil
            return
        }
        if let current = highlightedIndex {
            let next = current + delta
            if next < 0 {
                highlightedIndex = nil
            } else {
                highlightedIndex = min(next, count - 1)
            }
        } else if delta > 0 {
            highlightedIndex = 0
        }
    }
}

private final class ChatNameConfirmWindow: NSPanel {
    var onMove: (Int) -> Void = { _ in }
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: ChatNameConfirmPanel.width, height: 320),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        FloatingCapsule.configure(self)
        becomesKeyOnlyIfNeeded = false
        isMovable = true
        isMovableByWindowBackground = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: onMove(1)
        case 126: onMove(-1)
        case 36, 76: onConfirm()
        default: super.keyDown(with: event)
        }
    }
}

private struct ChatNameConfirmView: View {
    @ObservedObject var state: ChatNameConfirmState
    let onConfirm: () -> Void
    let onPickFolder: (KnowledgeBaseFolder) -> Void
    let onCancel: () -> Void

    @State private var hoveredID: String?
    @State private var inputFocused = true

    private var displayedFolders: [KnowledgeBaseFolder] {
        state.displayedFolders
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Theme.brandPrimary)
                .frame(height: 4)

            header
            divider
            inputSection
            divider
            folderSection
            divider
            footer
        }
        .frame(width: ChatNameConfirmPanel.width)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                .strokeBorder(Theme.brandPrimary.opacity(0.45), lineWidth: 1.5)
        )
        .fixedSize()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Space.m) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.brandPrimary)
                    .frame(width: 28, height: 28)
                Image(systemName: "folder.badge.checkmark")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.onBrand)
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Space.s) {
                    Text(L10n.text("确认会话名"))
                        .font(Typo.rowTitle)
                        .foregroundStyle(Theme.ink)
                    StatusPill(text: L10n.text("微信流"), tone: .live)
                }
                Text(headerSubtitle)
                    .font(Typo.paneCaption)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Image(systemName: "xmark")
            }
            .buttonStyle(IconButtonStyle(size: 24, staticFeedback: true))
            .accessibilityLabel(Text(L10n.text("取消")))
        }
        .padding(.horizontal, Space.m + 2)
        .padding(.vertical, Space.m)
        .background(Theme.brandSoft.opacity(0.65))
    }

    private var headerSubtitle: String {
        if let from = state.matchedAliasFrom, !from.isEmpty {
            return L10n.format("已按上次归并记忆预填（原识别：%@）", from)
        }
        return L10n.text("回车直接导出，点击下方目录可归并。")
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.xs) {
                ConfirmNameTextField(
                    text: Binding(
                        get: { state.text },
                        set: { state.updateText($0) }
                    ),
                    placeholder: L10n.text("输入聊天或群名称"),
                    onConfirm: onConfirm,
                    onCancel: onCancel,
                    onMove: { state.moveHighlight(by: $0) },
                    onFocusChange: { inputFocused = $0 }
                )
                .frame(height: 20)

                if !state.text.isEmpty {
                    Button {
                        state.clearText()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(L10n.text("清除输入")))
                }
            }
            .padding(.horizontal, Space.m - 2)
            .frame(height: 34)
            .background(
                Theme.sunken,
                in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(
                        inputFocused ? Theme.brandPrimary : Theme.inputStroke,
                        lineWidth: inputFocused ? 1.5 : Stroke.hairline
                    )
            )

            HStack(spacing: Space.xs) {
                if state.trimmedText.isEmpty {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.warning)
                    Text(L10n.text("请输入会话名"))
                        .font(Typo.caption)
                        .foregroundStyle(Theme.warning)
                } else if state.matchingExistingFolder != nil {
                    Image(systemName: "arrow.triangle.merge")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.brandPrimary)
                    Text(L10n.text("将归并到已有目录"))
                        .font(Typo.captionStrong)
                        .foregroundStyle(Theme.brandPrimary)
                } else {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.inkSecondary)
                    Text(L10n.text("将新建聊天目录"))
                        .font(Typo.caption)
                        .foregroundStyle(Theme.inkSecondary)
                }

                Spacer(minLength: Space.s)

                if !state.destinationLabel.isEmpty {
                    Text(state.destinationLabel)
                        .font(Typo.caption)
                        .foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, Space.m + 2)
        .padding(.vertical, Space.m)
    }

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.xs) {
                Text(L10n.text("已有聊天文件夹"))
                    .font(Typo.captionStrong)
                    .foregroundStyle(Theme.inkSecondary)
                Spacer(minLength: Space.s)
                if state.isFiltering, !state.existingFolders.isEmpty {
                    Button(L10n.text("显示全部")) {
                        state.showAllFolders()
                    }
                    .buttonStyle(.plain)
                    .font(Typo.caption)
                    .foregroundStyle(Theme.systemBlue)
                } else if !displayedFolders.isEmpty {
                    Text(L10n.format("%d 个", displayedFolders.count))
                        .font(Font.numeral(11, .medium))
                        .foregroundStyle(Theme.inkTertiary)
                }
            }

            if displayedFolders.isEmpty {
                emptyFoldersView
                    .frame(height: state.fixedListHeight, alignment: .center)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: ChatNameConfirmPanel.rowSpacing) {
                            ForEach(Array(displayedFolders.enumerated()), id: \.element.id) { index, folder in
                                folderRow(folder, index: index)
                                    .id(folder.id)
                            }
                        }
                    }
                    .compatScrollBounceBasedOnSize()
                    .compatOnChange(of: state.highlightedIndex) { _, highlighted in
                        guard let highlighted, displayedFolders.indices.contains(highlighted) else { return }
                        proxy.scrollTo(displayedFolders[highlighted].id, anchor: .center)
                    }
                }
                .frame(height: state.fixedListHeight)
            }
        }
        .padding(.horizontal, Space.m + 2)
        .padding(.vertical, Space.m - 2)
    }

    private var emptyFoldersView: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "tray")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.inkTertiary)
            Text(
                state.existingFolders.isEmpty
                    ? L10n.text("知识库里还没有已有聊天目录。")
                    : L10n.text("没有匹配的已有目录，按回车将新建。")
            )
            .font(Typo.paneCaption)
            .foregroundStyle(Theme.inkTertiary)
            .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s)
        .frame(maxWidth: .infinity)
    }

    private func folderRow(_ folder: KnowledgeBaseFolder, index: Int) -> some View {
        let isMatched = state.matchingExistingFolder?.id == folder.id
        let isHighlighted = state.highlightedIndex == index
        let isHovered = hoveredID == folder.id

        return Button {
            onPickFolder(folder)
        } label: {
            HStack(spacing: Space.s) {
                Image(systemName: isMatched ? "folder.fill.badge.plus" : "folder.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isMatched || isHighlighted ? Theme.brandPrimary : Theme.inkSecondary)
                    .frame(width: 18)

                Text(folder.name)
                    .font(Typo.paneBodyStrong)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: Space.s)

                if isMatched {
                    Text(L10n.text("当前"))
                        .font(Typo.micro)
                        .foregroundStyle(Theme.brandPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.brandSoft, in: Capsule())
                } else {
                    Text(Self.formatRelativeDate(folder.modifiedAt))
                        .font(Typo.micro)
                        .foregroundStyle(Theme.inkTertiary)
                }
            }
            .padding(.horizontal, Space.s + 2)
            .frame(height: ChatNameConfirmPanel.rowHeight)
            .background(
                rowBackground(matched: isMatched, highlighted: isHighlighted, hovered: isHovered),
                in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .strokeBorder(
                        isHighlighted
                            ? Theme.brandPrimary
                            : (isMatched ? Theme.brandPrimary.opacity(0.45) : .clear),
                        lineWidth: isHighlighted ? 1.5 : Stroke.hairline
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressButtonStyle(staticFeedback: true))
        .onHover { hoveredID = $0 ? folder.id : (hoveredID == folder.id ? nil : hoveredID) }
    }

    private func rowBackground(matched: Bool, highlighted: Bool, hovered: Bool) -> Color {
        if highlighted || matched { return Theme.brandSoft }
        if hovered { return Theme.hover }
        return Theme.surfaceSecondary.opacity(0.65)
    }

    private var footer: some View {
        HStack(spacing: Space.s) {
            Button(L10n.text("取消"), action: onCancel)
                .buttonStyle(SettingsActionButtonStyle(width: nil))
            Spacer(minLength: Space.s)
            Button(action: onConfirm) {
                HStack(spacing: 4) {
                    Text(L10n.text("确认导出"))
                    Text(verbatim: "↵")
                        .font(Typo.captionStrong)
                        .opacity(0.85)
                }
            }
            .buttonStyle(SettingsActionButtonStyle(primary: true, width: nil))
            .disabled(state.trimmedText.isEmpty && state.highlightedFolder == nil)
        }
        .padding(.horizontal, Space.m + 2)
        .padding(.vertical, Space.m - 2)
        .background(Theme.background)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: Stroke.hairline)
    }

    private static func formatRelativeDate(_ date: Date, now: Date = Date()) -> String {
        guard date > .distantPast else { return "" }
        let delta = max(0, now.timeIntervalSince(date))
        if delta < 60 { return L10n.text("刚刚") }
        let minutes = Int(delta / 60)
        if minutes < 60 { return L10n.format("%d 分钟前", minutes) }
        let hours = Int(delta / 3600)
        if hours < 24 { return L10n.format("%d 小时前", hours) }
        let days = Int(delta / 86400)
        if days < 7 { return L10n.format("%d 天前", days) }
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }
}

/// 包装原生 `NSTextField`：在 `.nonactivatingPanel` 后台浮窗下稳定拿第一响应者、支持中文 IME 选词，
/// 且 Return / Esc / ↑ / ↓ 均能准确路由（IME 组合态回车不会误触提交）。
private struct ConfirmNameTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onConfirm: () -> Void
    let onCancel: () -> Void
    let onMove: (Int) -> Void
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        field.textColor = NSColor.labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.stringValue = text
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        field.placeholderString = placeholder
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ConfirmNameTextField

        init(_ parent: ConfirmNameTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onFocusChange(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.onConfirm()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMove(1)
                return true
            case #selector(NSResponder.moveUp(_:)):
                parent.onMove(-1)
                return true
            default:
                return false
            }
        }
    }
}
