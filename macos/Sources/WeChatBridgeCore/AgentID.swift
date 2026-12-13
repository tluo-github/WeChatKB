import Foundation

/// A local AI agent that can receive forwarded chats and use Agent Skills.
public enum AgentID: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case codex
    case claudeCode
    case agy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claudeCode: return "Claude Code"
        case .agy: return "agy"
        }
    }

    public var bundleIdentifier: String { bundleIdentifiers[0] }

    public var bundleIdentifiers: [String] {
        switch self {
        case .codex: return ["com.googlecode.iterm2", "com.apple.Terminal", "com.openai.codex"]
        case .claudeCode: return ["com.googlecode.iterm2", "com.apple.Terminal", "com.anthropic.claudefordesktop"]
        case .agy: return ["com.googlecode.iterm2", "com.apple.Terminal"]
        }
    }

    public var logoSuffix: String {
        switch self {
        case .codex: return "chatgpt"
        case .claudeCode: return "claude"
        case .agy: return "agy"
        }
    }

    /// Parses current or legacy raw identifiers.
    public static func parse(_ raw: String) -> AgentID? {
        switch raw {
        case "codex", "chatGPTCodex": return .codex
        case "claudeCode", "claude": return .claudeCode
        case "agy", "antigravity": return .agy
        default: return nil
        }
    }

    /// Decodes a list of agent identifiers while ignoring retired/unknown values.
    public static func decodeList(_ rawValues: [String]) -> [AgentID] {
        var seen = Set<AgentID>()
        return rawValues.compactMap(parse).filter { seen.insert($0).inserted }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let agent = Self.parse(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown agent id: \(raw)"
            )
        }
        self = agent
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func matching(bundleIdentifier: String) -> AgentID? {
        switch bundleIdentifier {
        case "com.openai.codex": return .codex
        case "com.anthropic.claudefordesktop": return .claudeCode
        default: return nil
        }
    }

    public static func matching(_ action: ShareAction) -> AgentID? {
        switch action {
        case .codex: return .codex
        case .claudeCode: return .claudeCode
        case .agy: return .agy
        case .folder, .collect, .haiyin, .clipboard, .custom: return nil
        }
    }
}

/// One local skill package shipped with WeChatBridge.
public struct OfficialSkill: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let version: String
    /// Directory under `Resources/Skills`.
    public let package: String?
    public let supportedAgents: [AgentID]
    public let author: String?

    public init(
        id: String,
        name: String,
        summary: String,
        version: String,
        package: String?,
        supportedAgents: [AgentID],
        author: String? = nil
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.version = version
        self.package = package
        self.supportedAgents = supportedAgents
        self.author = author
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, version, package, supportedAgents, author
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        summary = try container.decode(String.self, forKey: .summary)
        version = try container.decode(String.self, forKey: .version)
        package = try container.decodeIfPresent(String.self, forKey: .package)
        let rawAgents = try container.decodeIfPresent([String].self, forKey: .supportedAgents) ?? []
        let parsed = AgentID.decodeList(rawAgents)
        supportedAgents = parsed.isEmpty ? AgentID.allCases : parsed
        author = try container.decodeIfPresent(String.self, forKey: .author)
    }
}

public struct OfficialSkillCatalog: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let skills: [OfficialSkill]

    public init(schemaVersion: Int = 1, skills: [OfficialSkill]) {
        self.schemaVersion = schemaVersion
        self.skills = skills
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    public static func load(from resourcesRoot: URL) throws -> OfficialSkillCatalog {
        let url = resourcesRoot
            .appendingPathComponent("Skills", isDirectory: true)
            .appendingPathComponent("catalog.json")
        let data = try Data(contentsOf: url)
        let catalog = try decoder().decode(OfficialSkillCatalog.self, from: data)
        guard catalog.schemaVersion == 1 else {
            throw SkillError(L10n.text("技能清单版本不受支持。"))
        }
        var seen = Set<String>()
        for skill in catalog.skills {
            guard !skill.id.isEmpty, seen.insert(skill.id).inserted else {
                throw SkillError(L10n.text("技能清单内容无效。"))
            }
            guard SkillId.isValid(skill.id) else {
                throw SkillError(L10n.format(
                    "技能 ID「%@」不符合规范：只能包含小写字母、数字和连字符。",
                    skill.id
                ))
            }
        }
        return catalog
    }
}
