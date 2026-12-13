import Foundation

/// What the user asked for when they picked an entry in the system Share menu.
///
/// macOS builds that menu from signed extension bundles, so one entry means one
/// `.appex`. All of WeChatBridge's extensions run the same code and tell themselves
/// apart by this value, read from their own `Info.plist`.
public enum ShareAction: String, Codable, Sendable, CaseIterable {
    /// Export standard Markdown + unpacked attachments + original archive into
    /// the configured knowledge-base folder, organized by chat name.
    case folder
    /// Hand the chat to 海印 (`desk-cli inbox`), which picks the skill,
    /// the working folder and opens a dedicated AI session.
    case haiyin
    /// Retain this batch for a multi-batch collection (>100 messages).
    case collect
    /// Forward to Codex (CLI in iTerm2/Terminal, or configured app).
    case codex
    /// Forward to Claude Code (CLI in iTerm2/Terminal, or configured app).
    case claudeCode
    /// Forward to agy (CLI in iTerm2/Terminal, or configured app).
    case agy
    /// Put the files on the clipboard and stop there.
    case clipboard
    /// Ask which custom app or terminal to forward to.
    case custom

    public static let infoDictionaryKey = "DKShareAction"

    /// The extension's own declaration. Falling back to `.clipboard` keeps a
    /// mis-built bundle useful without inventing a destination.
    public static var declared: ShareAction {
        let raw = Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey) as? String
        return raw.flatMap(ShareAction.fromRaw) ?? .clipboard
    }

    private static func fromRaw(_ raw: String) -> ShareAction? {
        if let direct = ShareAction(rawValue: raw) { return direct }
        switch raw {
        case "shelf": return .clipboard
        case "claude": return .claudeCode
        case "obsidian": return .folder
        case "doubao", "qwen", "workBuddy", "weSight", "deepSeekHarness": return .custom
        default: return nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let action = Self.fromRaw(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown share action: \(raw)"
            )
        }
        self = action
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// True for CLI-first AI agent entries that target iTerm2 / Terminal by default.
    public var isCLIAgent: Bool {
        switch self {
        case .codex, .claudeCode, .agy: return true
        case .folder, .collect, .haiyin, .clipboard, .custom: return false
        }
    }

    /// The primary bundle identifier for actions that drive an app.
    public var targetBundleIdentifier: String? { targetBundleIdentifiers.first }

    /// Candidate bundle identifiers to drive, in preference order.
    /// CLI agent entries prefer iTerm2, then macOS Terminal (always present),
    /// then any matching desktop app if installed.
    public var targetBundleIdentifiers: [String] {
        switch self {
        case .codex: return ["com.googlecode.iterm2", "com.apple.Terminal", "com.openai.codex"]
        case .claudeCode: return ["com.googlecode.iterm2", "com.apple.Terminal", "com.anthropic.claudefordesktop"]
        case .agy: return ["com.googlecode.iterm2", "com.apple.Terminal"]
        case .collect, .haiyin, .clipboard, .custom, .folder: return []
        }
    }

    /// Whether the app still has something to do once the files are durable.
    public var needsIntent: Bool {
        switch self {
        case .collect, .clipboard: return false
        case .folder, .codex, .claudeCode, .agy, .haiyin, .custom: return true
        }
    }

    /// Short destination name shown in history and failure notices.
    public var targetDisplayName: String {
        switch self {
        case .folder: return L10n.text("Markdown 知识库")
        case .collect: return L10n.text("分批收集")
        case .codex: return "Codex"
        case .claudeCode: return "Claude Code"
        case .agy: return "agy"
        case .haiyin: return L10n.text("海印")
        case .clipboard: return L10n.text("剪贴板")
        case .custom: return L10n.text("所选应用")
        }
    }

    /// The entry as it is worded in the system Share menu (`Scripts/share-slots.sh`).
    public var entryTitle: String {
        switch self {
        case .folder: return L10n.text("导出 Markdown")
        case .collect: return L10n.text("分批收集到微信流")
        case .codex: return L10n.text("发给 Codex")
        case .claudeCode: return L10n.text("发给 Claude Code")
        case .agy: return L10n.text("发给 agy")
        case .haiyin: return L10n.text("到海印处理")
        case .clipboard: return L10n.text("复制到剪贴板")
        case .custom: return L10n.text("发送到自定义")
        }
    }

    /// The extension bundle suffix stamped by `make-app.sh`.
    public var bundleIdentifierSuffix: String {
        switch self {
        case .folder: return "ShareFolder"
        case .collect: return "ShareCollection"
        case .codex: return "ShareCodex"
        case .claudeCode: return "ShareClaudeCode"
        case .agy: return "ShareAgy"
        case .haiyin: return "ShareHaiyin"
        case .clipboard: return "ShareClipboard"
        case .custom: return "ShareCustom"
        }
    }
}

/// A one-shot request attached to a committed batch.
public struct BatchIntent: Codable, Sendable, Hashable {
    public static let fileName = "intent.json"
    public static let currentSchemaVersion = 1
    public static let freshnessWindow: TimeInterval = 90

    public let schemaVersion: Int
    public let action: ShareAction
    public let requestedAt: Date
    public let targetBundleIdentifier: String?
    public let targetDisplayName: String?

    public init(
        action: ShareAction,
        requestedAt: Date,
        target: ForwardTarget? = nil,
        schemaVersion: Int = currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.action = action
        self.requestedAt = requestedAt
        targetBundleIdentifier = target?.bundleIdentifier
        targetDisplayName = target?.displayName
    }

    public var target: ForwardTarget? {
        guard let targetBundleIdentifier else { return nil }
        return ForwardTarget(
            bundleIdentifier: targetBundleIdentifier,
            displayName: targetDisplayName ?? targetBundleIdentifier,
            addedAt: requestedAt
        )
    }

    public func isFresh(now: Date = Date()) -> Bool {
        now.timeIntervalSince(requestedAt) < Self.freshnessWindow
    }
}
