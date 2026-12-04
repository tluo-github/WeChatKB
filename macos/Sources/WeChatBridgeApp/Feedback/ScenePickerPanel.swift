import AppKit
import WeChatBridgeCore
import SwiftUI

/// Lets a group choose one scene or continue without one.
@MainActor
final class ScenePickerPanel {
    enum Answer: Sendable {
        case picked(WeChatScene)
        case cancelled
        case expired
    }

    static let visibleRows = 6
    static let rowHeight: CGFloat = 48
    static let rowSpacing: CGFloat = 6
    static let width: CGFloat = 360

    private let state = ScenePickerState()
    private var window: ScenePickerWindow?
    private var pending: CheckedContinuation<Answer, Never>?
    private var scenes: [WeChatScene] = []
    private var deadline: Task<Void, Never>?

    func choose(from scenes: [WeChatScene], place: (NSSize) -> NSRect) async -> Answer {
        await withCheckedContinuation { continuation in
            present(scenes, place: place, continuation: continuation)
        }
    }

    private func present(
        _ scenes: [WeChatScene],
        place: (NSSize) -> NSRect,
        continuation: CheckedContinuation<Answer, Never>
    ) {
        if pending != nil { finish(.cancelled) }
        pending = continuation
        self.scenes = scenes
        state.highlighted = 0
        state.selectedID = nil

        let window = makeWindow()
        self.window = window
        let hosting = ToastHostingView(rootView: view)
        window.contentView = hosting
        let size = NSSize(
            width: Self.width,
            height: max(Self.height(rows: scenes.count), FloatingCapsule.measure(hosting).height)
        )
        let frame = FloatingCapsule.fitted(place(size), to: hosting)
        window.setFrame(frame, display: true)
        hosting.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)
        hosting.layoutSubtreeIfNeeded()
        window.invalidateShadow()
        window.alphaValue = Motion.systemReducesMotion ? 1 : 0
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()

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

    private static func height(rows: Int) -> CGFloat {
        let chrome: CGFloat = 152
        let visible = max(min(rows, visibleRows), 1)
        let listHeight = rowHeight * CGFloat(visible) + rowSpacing * CGFloat(max(visible - 1, 0))
        return chrome + listHeight
    }

    private var view: ScenePickerView {
        ScenePickerView(
            scenes: scenes,
            state: state,
            onToggle: { [weak self] index in self?.toggle(at: index) },
            onConfirm: { [weak self] in self?.finishSelection() },
            onDirect: { [weak self] in self?.finish(.cancelled) }
        )
    }

    private func makeWindow() -> ScenePickerWindow {
        let window = ScenePickerWindow()
        window.onMove = { [weak self] delta in
            guard let self else { return }
            self.state.move(by: delta, count: self.scenes.count)
        }
        window.onConfirm = { [weak self] in
            self?.finishSelection()
        }
        window.onCancel = { [weak self] in self?.finish(.cancelled) }
        return window
    }

    private func toggle(at index: Int) {
        guard scenes.indices.contains(index) else { return }
        let id = scenes[index].id
        state.selectedID = state.selectedID == id ? nil : id
    }

    private func finishSelection() {
        guard let selectedID = state.selectedID,
              let scene = scenes.first(where: { $0.id == selectedID })
        else {
            finish(.cancelled)
            return
        }
        finish(.picked(scene))
    }

    private func finish(_ answer: Answer) {
        guard let continuation = pending else { return }
        pending = nil
        deadline?.cancel()
        deadline = nil
        scenes = []
        state.selectedID = nil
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
private final class ScenePickerState: ObservableObject {
    @Published var highlighted = 0
    @Published var selectedID: String?

    func move(by delta: Int, count: Int) {
        guard count > 0 else { return }
        highlighted = min(max(highlighted + delta, 0), count - 1)
    }
}

private final class ScenePickerWindow: NSPanel {
    var onMove: (Int) -> Void = { _ in }
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: ScenePickerPanel.width, height: 180),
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

private struct ScenePickerView: View {
    let scenes: [WeChatScene]
    @ObservedObject var state: ScenePickerState
    let onToggle: (Int) -> Void
    let onConfirm: () -> Void
    let onDirect: () -> Void

    @State private var hovered: Int?

    private var visibleCount: Int {
        min(max(scenes.count, 1), ScenePickerPanel.visibleRows)
    }

    private var listHeight: CGFloat {
        ScenePickerPanel.rowHeight * CGFloat(visibleCount)
            + ScenePickerPanel.rowSpacing * CGFloat(max(visibleCount - 1, 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Theme.brandPrimary)
                .frame(height: 4)

            HStack(alignment: .top, spacing: Space.m) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.brandPrimary)
                        .frame(width: 28, height: 28)
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.onBrand)
                }
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Space.s) {
                        Text(L10n.text("选择场景"))
                            .font(Typo.rowTitle)
                            .foregroundStyle(Theme.ink)
                        StatusPill(text: L10n.text("微信流"), tone: .live)
                    }
                    Text(L10n.text("每次转发只加载一个场景，也可以直接转发。"))
                        .font(Typo.paneCaption)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(action: onDirect) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(IconButtonStyle(size: 24, staticFeedback: true))
                .accessibilityLabel(Text(L10n.text("关闭")))
            }
            .padding(.horizontal, Space.m + 2)
            .padding(.vertical, Space.m)
            .background(Theme.brandSoft.opacity(0.65))

            Rectangle()
                .fill(Theme.border)
                .frame(height: Stroke.hairline)

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: ScenePickerPanel.rowSpacing) {
                        ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                            let selected = state.selectedID == scene.id
                            let active = state.highlighted == index || hovered == index
                            Button { onToggle(index) } label: {
                                HStack(spacing: Space.m) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(selected ? Theme.brandPrimary : Theme.inkTertiary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(scene.name)
                                            .font(Typo.paneBodyStrong)
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(1)
                                        Text(scene.summary.isEmpty ? L10n.text("没有一句话说明") : scene.summary)
                                            .font(Typo.paneCaption)
                                            .foregroundStyle(Theme.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: Space.s)
                                }
                                .padding(.horizontal, Space.m)
                                .frame(height: ScenePickerPanel.rowHeight)
                                .background(
                                    selected
                                        ? Theme.brandSoft
                                        : (active ? Theme.hover : Theme.surfaceSecondary),
                                    in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                        .strokeBorder(
                                            selected
                                                ? Theme.brandPrimary
                                                : (active ? Theme.borderStrong : Theme.border),
                                            lineWidth: selected ? 1.5 : Stroke.hairline
                                        )
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PlainPressButtonStyle(staticFeedback: true))
                            .onHover { hovered = $0 ? index : nil }
                            .id(scene.id)
                        }
                    }
                }
                .compatScrollBounceBasedOnSize()
                .compatOnChange(of: state.highlighted) { _, highlighted in
                    guard scenes.indices.contains(highlighted) else { return }
                    proxy.scrollTo(scenes[highlighted].id, anchor: .center)
                }
            }
            .frame(height: listHeight)
            .padding(.horizontal, Space.m + 2)
            .padding(.vertical, Space.m)

            Rectangle()
                .fill(Theme.border)
                .frame(height: Stroke.hairline)

            HStack(spacing: Space.s) {
                Button(L10n.text("直接转发"), action: onDirect)
                    .buttonStyle(SettingsActionButtonStyle(width: nil))
                Spacer(minLength: Space.s)
                Button(L10n.text("使用此场景"), action: onConfirm)
                    .buttonStyle(SettingsActionButtonStyle(primary: true, width: nil))
                    .disabled(state.selectedID == nil)
            }
            .padding(.horizontal, Space.m + 2)
            .padding(.vertical, Space.m - 2)
            .background(Theme.background)
        }
        .frame(width: ScenePickerPanel.width)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                .strokeBorder(Theme.brandPrimary.opacity(0.45), lineWidth: 1.5)
        )
        .fixedSize()
    }
}
