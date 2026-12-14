import WeChatBridgeCore
import Foundation

/// A scene chosen by a global shortcut, waiting for the next share to consume it.
struct PendingSceneSelection: Codable, Sendable, Hashable {
    var sceneID: String
    var selectedAt: Date
}

/// Local application preferences (100% offline, UserDefaults only).
@MainActor
final class Preferences: ObservableObject {
    private enum Key {
        static let onboardingCompleted = "com.wechatkb.onboardingCompleted"
        static let onboardingStep = "onboardingStep"
        static let historyRetentionDays = "com.wechatkb.historyRetentionDays"
        static let showInDock = "com.wechatkb.showInDock"
        static let legacyPrompt = "com.wechatkb.attachedPrompt"
        static let scenes = "com.wechatkb.scenes.v3"
        static let scenesV2 = "com.wechatkb.scenes.v2"
        static let askOnFirstScene = "com.wechatkb.askOnFirstScene"
        static let groupMemory = "com.wechatkb.groupMemory.v1"
        static let pendingScene = "com.wechatkb.pendingScene.v1"
        static let folderDeliveryPath = "com.wechatkb.folderDeliveryPath"
        static let folderDeliverySubfolder = "com.wechatkb.folderDeliverySubfolder"
        static let cliTerminalBundleIdentifier = "com.wechatkb.cliTerminalBundleIdentifier"
        static let cliExportMarkdownBeforePaste = "com.wechatkb.cliExportMarkdownBeforePaste"
        static let exportFolderMigrated = "com.wechatkb.exportFolderMigrated.v1"
        static let confirmChatNameBeforeExport = "com.wechatkb.confirmChatNameBeforeExport"
        static let chatNameAliases = "com.wechatkb.chatNameAliases.v1"
    }

    static let defaultHistoryRetentionDays = 7

    /// Default root directory for the Markdown knowledge base.
    static var defaultFolderDeliveryPath: String {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .path
    }

    /// Matches the app's name so people recognise the folder in Finder.
    /// Until 1.0.3 it was `WeChatKB`; see `migrateExportFolderIfNeeded()`.
    static let defaultFolderDeliverySubfolder = ExportFolderMigration.currentSubfolder

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        onboardingCompleted = defaults.bool(forKey: Key.onboardingCompleted)
        onboardingStep = defaults.object(forKey: Key.onboardingStep) as? Int ?? 0
        historyRetentionDays = defaults.object(forKey: Key.historyRetentionDays) as? Int
            ?? Self.defaultHistoryRetentionDays
        showInDock = defaults.object(forKey: Key.showInDock) as? Bool ?? true
        scenes = defaults.data(forKey: Key.scenes)
            .flatMap { try? JSONDecoder().decode(SceneSettings.self, from: $0) }
            ?? defaults.data(forKey: Key.scenesV2)
                .flatMap { try? JSONDecoder().decode(SceneSettings.self, from: $0) }
            ?? defaults.data(forKey: Key.legacyPrompt)
                .flatMap { try? JSONDecoder().decode(SceneSettings.self, from: $0) }
            ?? SceneSettings.makeDefault()
        askOnFirstScene = defaults.object(forKey: Key.askOnFirstScene) as? Bool ?? true
        groupMemory = defaults.data(forKey: Key.groupMemory)
            .flatMap { try? JSONDecoder().decode([String: GroupMemory].self, from: $0) } ?? [:]
        pendingScene = defaults.data(forKey: Key.pendingScene)
            .flatMap { try? JSONDecoder().decode(PendingSceneSelection.self, from: $0) }
        folderDeliveryPath = defaults.string(forKey: Key.folderDeliveryPath)
            ?? Self.defaultFolderDeliveryPath
        folderDeliverySubfolder = defaults.string(forKey: Key.folderDeliverySubfolder)
            ?? Self.defaultFolderDeliverySubfolder
        cliTerminalBundleIdentifier = defaults.string(forKey: Key.cliTerminalBundleIdentifier) ?? ""
        cliExportMarkdownBeforePaste = defaults.object(forKey: Key.cliExportMarkdownBeforePaste) as? Bool ?? true
        confirmChatNameBeforeExport = defaults.object(forKey: Key.confirmChatNameBeforeExport) as? Bool ?? true
        chatNameAliases = defaults.data(forKey: Key.chatNameAliases)
            .flatMap { try? JSONDecoder().decode(ChatNameAliases.self, from: $0) }
            ?? ChatNameAliases()
        // 「发给 Codex / Claude Code / agy」不再走海印（v1.0.6 起），旧开关直接清掉。
        defaults.removeObject(forKey: "com.wechatkb.preferAgentDesk.v1")
    }

    @Published var onboardingCompleted: Bool {
        didSet { defaults.set(onboardingCompleted, forKey: Key.onboardingCompleted) }
    }

    @Published var onboardingStep: Int {
        didSet { defaults.set(onboardingStep, forKey: Key.onboardingStep) }
    }

    /// 0 means "从不".
    @Published var historyRetentionDays: Int {
        didSet { defaults.set(historyRetentionDays, forKey: Key.historyRetentionDays) }
    }

    @Published var showInDock: Bool {
        didSet { defaults.set(showInDock, forKey: Key.showInDock) }
    }

    @Published var scenes: SceneSettings {
        didSet {
            guard let data = try? JSONEncoder().encode(scenes) else { return }
            defaults.set(data, forKey: Key.scenes)
        }
    }

    @Published var askOnFirstScene: Bool {
        didSet { defaults.set(askOnFirstScene, forKey: Key.askOnFirstScene) }
    }

    @Published var groupMemory: [String: GroupMemory] {
        didSet {
            guard let data = try? JSONEncoder().encode(groupMemory) else { return }
            defaults.set(data, forKey: Key.groupMemory)
        }
    }

    @Published private(set) var pendingScene: PendingSceneSelection? {
        didSet {
            guard let pendingScene, let data = try? JSONEncoder().encode(pendingScene) else {
                defaults.removeObject(forKey: Key.pendingScene)
                return
            }
            defaults.set(data, forKey: Key.pendingScene)
        }
    }

    /// Root folder for Markdown knowledge-base exports.
    @Published var folderDeliveryPath: String {
        didSet { defaults.set(folderDeliveryPath, forKey: Key.folderDeliveryPath) }
    }

    /// Subfolder inside `folderDeliveryPath` (empty writes directly under `folderDeliveryPath`).
    @Published var folderDeliverySubfolder: String {
        didSet { defaults.set(folderDeliverySubfolder, forKey: Key.folderDeliverySubfolder) }
    }

    /// Moves `~/Documents/WeChatKB/` to `~/Documents/微信流/` (leaving a link
    /// behind) and points the preference at it. Only the default location is
    /// ever touched; see `ExportFolderMigration` for the rules.
    ///
    /// Called right before an export, when the app is about to write into
    /// Documents anyway, so a new user is never asked for Documents access
    /// just for launching the app. `onlyIfLegacyNameSaved` lets launch run it
    /// early for people who have explicitly saved the old name, so 设置 shows
    /// the new folder straight away.
    func migrateExportFolderIfNeeded(onlyIfLegacyNameSaved: Bool = false) {
        guard !defaults.bool(forKey: Key.exportFolderMigrated) else { return }
        let storedSubfolder = defaults.string(forKey: Key.folderDeliverySubfolder)
        if onlyIfLegacyNameSaved, storedSubfolder != ExportFolderMigration.legacySubfolder { return }
        let result = ExportFolderMigration.migrate(
            storedSubfolder: storedSubfolder,
            storedRoot: defaults.string(forKey: Key.folderDeliveryPath),
            defaultRoot: Self.defaultFolderDeliveryPath
        )
        if storedSubfolder != result.subfolder {
            folderDeliverySubfolder = result.subfolder
        }
        // Both folders present (or a failed rename): try again next time, in
        // case the user tidies up; every other outcome is final.
        if result.outcome != .keptLegacy {
            defaults.set(true, forKey: Key.exportFolderMigrated)
        }
    }

    /// Explicit terminal/app bundle identifier for Codex / Claude Code / agy.
    /// Empty means auto-detect: iTerm2 (`com.googlecode.iterm2`) first, then macOS Terminal.
    @Published var cliTerminalBundleIdentifier: String {
        didSet { defaults.set(cliTerminalBundleIdentifier, forKey: Key.cliTerminalBundleIdentifier) }
    }

    /// When forwarding to a terminal CLI (Codex / Claude Code / agy in iTerm2),
    /// export the WeChat archive into clean Markdown + attachments first and
    /// paste the `.md` file path instead of the raw `.zip` path.
    @Published var cliExportMarkdownBeforePaste: Bool {
        didSet { defaults.set(cliExportMarkdownBeforePaste, forKey: Key.cliExportMarkdownBeforePaste) }
    }

    /// 导出到知识库或到海印处理落盘前，弹出轻巧浮窗确认/归并会话名（默认开启，回车直过）。
    @Published var confirmChatNameBeforeExport: Bool {
        didSet { defaults.set(confirmChatNameBeforeExport, forKey: Key.confirmChatNameBeforeExport) }
    }

    /// 持久化记住「自动识别名 → 用户确认/归并后的会话名」别名映射。
    @Published var chatNameAliases: ChatNameAliases {
        didSet {
            guard let data = try? JSONEncoder().encode(chatNameAliases) else { return }
            defaults.set(data, forKey: Key.chatNameAliases)
        }
    }

    func recordChatNameAlias(detected: String?, confirmed: String) {
        var updated = chatNameAliases
        updated.record(detected: detected, confirmed: confirmed)
        if updated != chatNameAliases {
            chatNameAliases = updated
        }
    }

    func selectSceneForNextForward(id: String) {
        pendingScene = PendingSceneSelection(sceneID: id, selectedAt: Date())
    }

    func consumePendingSceneID(now: Date = Date()) -> String? {
        guard let selection = pendingScene else { return nil }
        pendingScene = nil
        guard now.timeIntervalSince(selection.selectedAt) <= 60 else { return nil }
        return selection.sceneID
    }
}
