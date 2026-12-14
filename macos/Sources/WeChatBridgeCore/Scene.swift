import Foundation

/// One locally stored scene. The package-only metadata stays on the scene so
/// exporting it is lossless, while `enabled` remains a local decision.
public struct WeChatScene: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var instruction: String
    public var outputSpec: String
    public var keywords: [String]
    public var enabled: Bool
    public var packageVersion: String
    public var author: String
    public var applicability: String
    public var requiredSkillIDs: [String]
    public var compatibleAgents: [AgentID]
    public var isOfficial: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        summary: String = "",
        instruction: String,
        outputSpec: String,
        keywords: [String] = [],
        enabled: Bool = false,
        packageVersion: String = "1.0.0",
        author: String = "",
        applicability: String = "",
        requiredSkillIDs: [String] = [],
        compatibleAgents: [AgentID] = AgentID.allCases,
        isOfficial: Bool = false
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.instruction = instruction
        self.outputSpec = outputSpec
        self.keywords = keywords
        self.enabled = enabled
        self.packageVersion = packageVersion
        self.author = author
        self.applicability = applicability
        self.requiredSkillIDs = requiredSkillIDs
        self.compatibleAgents = compatibleAgents
        self.isOfficial = isOfficial
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        instruction = try container.decode(String.self, forKey: .instruction)
        outputSpec = try container.decode(String.self, forKey: .outputSpec)
        keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        packageVersion = try container.decodeIfPresent(String.self, forKey: .packageVersion) ?? "1.0.0"
        author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        applicability = try container.decodeIfPresent(String.self, forKey: .applicability) ?? ""
        requiredSkillIDs = try container.decodeIfPresent([String].self, forKey: .requiredSkillIDs) ?? []
        let rawAgents = try container.decodeIfPresent([String].self, forKey: .compatibleAgents)
        let decodedAgents = rawAgents.map(AgentID.decodeList)
        compatibleAgents = decodedAgents.flatMap { $0.isEmpty ? nil : $0 } ?? AgentID.allCases
        isOfficial = try container.decodeIfPresent(Bool.self, forKey: .isOfficial)
            ?? id.hasPrefix("wechatflow.")
    }

    /// Every skill the scene depends on: inline `{{skill:id}}` references in
    /// the prompt first, then declared ids not referenced inline.
    public var effectiveSkillIDs: [String] {
        var seen = Set<String>()
        return (SkillReference.parse(instruction)
            + SkillReference.parse(outputSpec)
            + requiredSkillIDs)
            .filter { seen.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case summary
        case instruction
        case outputSpec
        case keywords
        case enabled
        case packageVersion
        case author
        case applicability
        case requiredSkillIDs
        case compatibleAgents
        case isOfficial
    }
}

/// The public, article-distributable form. It deliberately excludes local
/// switches and group bindings so importing a newer package cannot overwrite
/// the user's choices.
public struct ScenePackage: Codable, Hashable, Sendable {
    /// 3 adds inline `{{skill:id}}` references inside the prompt text.
    public static let currentSchemaVersion = 3

    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let version: String
    public let author: String
    public let applicability: String
    public let keywords: [String]
    public let instruction: String
    public let outputSpec: String
    public let requiredSkillIDs: [String]
    public let compatibleAgents: [AgentID]
    public let isOfficial: Bool

    public init(scene: WeChatScene, schemaVersion: Int = currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        id = scene.id
        name = scene.name
        version = scene.packageVersion
        author = scene.author
        applicability = scene.applicability
        keywords = scene.keywords
        instruction = scene.instruction
        outputSpec = scene.outputSpec
        requiredSkillIDs = scene.effectiveSkillIDs
        compatibleAgents = scene.compatibleAgents
        isOfficial = scene.isOfficial
    }

    public var scene: WeChatScene {
        WeChatScene(
            id: id,
            name: name,
            summary: applicability,
            instruction: instruction,
            outputSpec: outputSpec,
            keywords: keywords,
            enabled: false,
            packageVersion: version,
            author: author,
            applicability: applicability,
            requiredSkillIDs: requiredSkillIDs,
            compatibleAgents: compatibleAgents,
            isOfficial: isOfficial
        )
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(String.self, forKey: .version)
        author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        applicability = try container.decodeIfPresent(String.self, forKey: .applicability) ?? ""
        keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
        instruction = try container.decode(String.self, forKey: .instruction)
        outputSpec = try container.decodeIfPresent(String.self, forKey: .outputSpec) ?? ""
        requiredSkillIDs = try container.decodeIfPresent([String].self, forKey: .requiredSkillIDs) ?? []
        let rawAgents = try container.decodeIfPresent([String].self, forKey: .compatibleAgents)
        let decodedAgents = rawAgents.map(AgentID.decodeList)
        compatibleAgents = decodedAgents.flatMap { $0.isEmpty ? nil : $0 } ?? AgentID.allCases
        isOfficial = try container.decodeIfPresent(Bool.self, forKey: .isOfficial) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case name
        case version
        case author
        case applicability
        case keywords
        case instruction
        case outputSpec
        case requiredSkillIDs
        case compatibleAgents
        case isOfficial
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

/// Dotted numeric versions are enough for editorial packages and give a
/// deterministic update rule without taking a SemVer dependency.
public struct SceneVersion: Comparable, Hashable, Sendable {
    public let components: [Int]

    public init?(_ raw: String) {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var values: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy(\.isNumber),
                  let value = Int(part)
            else { return nil }
            values.append(value)
        }
        while values.count > 1, values.last == 0 { values.removeLast() }
        components = values
    }

    public static func < (lhs: SceneVersion, rhs: SceneVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}

/// The scene library and its forward attachment switch.
public struct SceneSettings: Codable, Hashable, Sendable {
    public var scenes: [WeChatScene]
    public var defaultSceneID: String?
    public var attachToForwards: Bool

    public init(
        scenes: [WeChatScene],
        defaultSceneID: String? = nil,
        attachToForwards: Bool = false
    ) {
        self.scenes = scenes
        self.defaultSceneID = defaultSceneID
        self.attachToForwards = attachToForwards
        normalize()
    }

    public static func makeDefault() -> SceneSettings {
        let scenes = starterScenes
        return SceneSettings(scenes: scenes)
    }

    public static var starterScenes: [WeChatScene] {
        [
            WeChatScene(
                id: "wechatflow.starter.customer-review",
                name: L10n.text("客户复盘"),
                summary: L10n.text("提取客户群里的需求、承诺、风险和下一步。"),
                instruction: L10n.text("阅读附件里的聊天记录，聚焦客户需求、业务结论、承诺和下一步推进。"),
                outputSpec: standardOutputSpec,
                keywords: ["客户", "甲方"],
                enabled: false,
                packageVersion: "1.0.0",
                author: "微信流",
                applicability: L10n.text("适合客户群、售后群和甲方沟通群。"),
                isOfficial: true
            ),
            WeChatScene(
                id: "wechatflow.starter.project-sync",
                name: L10n.text("项目周会"),
                summary: L10n.text("整理项目进展、阻塞、负责人和截止时间。"),
                instruction: L10n.text("阅读附件里的聊天记录，整理项目进展、决策、阻塞和待办。"),
                outputSpec: standardOutputSpec,
                keywords: ["项目", "周会"],
                enabled: false,
                packageVersion: "1.0.0",
                author: "微信流",
                applicability: L10n.text("适合项目群、跨团队协作群和固定周会群。"),
                isOfficial: true
            ),
            WeChatScene(
                id: "wechatflow.starter.daily-summary",
                name: L10n.text("日常摘要"),
                summary: L10n.text("按时间线总结一段群聊，保留关键事实和待办。"),
                instruction: L10n.text("阅读附件里的微信聊天记录，按时间线总结重要信息，不要逐条复述。"),
                outputSpec: standardOutputSpec,
                keywords: [],
                enabled: false,
                packageVersion: "1.0.0",
                author: "微信流",
                applicability: L10n.text("通用群聊摘要场景。"),
                isOfficial: true
            ),
            WeChatScene(
                id: "wechatflow.official.article-extract",
                name: L10n.text("公众号文章提取"),
                summary: L10n.text("从聊天记录中找出公众号文章，提取正文并整理成 Markdown。"),
                instruction: L10n.text("读取附件中的聊天记录，找出公众号文章链接或分享卡片，用 {{skill:wechat-article-extract}} 提取标题、公众号、发布时间、正文和图片，并保留原文链接。"),
                outputSpec: L10n.text("按文章逐篇输出 Markdown：标题、公众号、发布时间、核心摘要、正文、图片、原文链接。无法访问的文章明确标记。"),
                keywords: ["公众号", "文章"],
                enabled: false,
                packageVersion: "1.0.0",
                author: "微信流",
                applicability: L10n.text("适合包含公众号文章分享的群聊和收藏群。"),
                requiredSkillIDs: ["wechat-article-extract"],
                isOfficial: true
            ),
            WeChatScene(
                id: "wechatflow.official.article-download",
                name: L10n.text("公众号文章下载"),
                summary: L10n.text("把聊天里的公众号文章链接下载为本地 Markdown 归档，图片自动本地化。"),
                instruction: L10n.text("读取附件中的聊天记录，找出公众号文章链接（mp.weixin.qq.com），用 {{skill:wechat-article-download}} 下载为本地 Markdown 归档并保存正文图片。"),
                outputSpec: L10n.text("报告每篇文章的标题、输出目录、Markdown 文件路径以及下载失败的链接。"),
                keywords: ["公众号", "文章", "下载"],
                enabled: false,
                packageVersion: "1.0.0",
                author: "微信流",
                applicability: L10n.text("适合需要把公众号文章长期离线存档到本地知识库的群聊。"),
                requiredSkillIDs: ["wechat-article-download"],
                isOfficial: true
            ),
            WeChatScene(
                id: "wechatflow.official.video-download",
                name: L10n.text("视频号视频下载"),
                summary: L10n.text("把聊天里的视频号分享链接解析并下载为本地可播放的 mp4 文件。"),
                instruction: L10n.text("读取附件中的聊天记录，找出视频号分享链接（weixin.qq.com/sph/ 或 channels.weixin.qq.com），用 {{skill:wechat-video-download}} 解析并下载为本地可播放的 mp4 文件。"),
                outputSpec: L10n.text("报告每个视频的保存路径、文件大小、时长，以及无法解析或下载失败的链接。"),
                keywords: ["视频号", "视频", "下载"],
                enabled: false,
                packageVersion: "1.0.0",
                author: "微信流",
                applicability: L10n.text("适合包含视频号分享链接、需要把视频保存到本地的群聊和收藏群。"),
                requiredSkillIDs: ["wechat-video-download"],
                isOfficial: true
            ),
            WeChatScene(
                id: "wechatflow.official.video-reading",
                name: L10n.text("视频信息读取"),
                summary: L10n.text("读取聊天里的视频链接或文件，提炼逐字稿、摘要和关键时间点。"),
                instruction: L10n.text("读取附件中的聊天记录，找出视频链接或本地视频文件，用 {{skill:video-information-reading}} 提取可获得的逐字稿、摘要、关键结论和时间点，并保留来源。"),
                outputSpec: L10n.text("输出来源、时长、逐字稿或摘要、关键结论、关键时间点和无法读取的部分。"),
                keywords: ["视频", "抖音", "B站"],
                enabled: false,
                packageVersion: "1.0.0",
                author: "微信流",
                applicability: L10n.text("适合经常分享视频链接或视频文件的群聊。"),
                requiredSkillIDs: ["video-information-reading"],
                isOfficial: true
            ),
        ]
    }

    public static var standardOutputSpec: String {
        L10n.text("输出以下六项：1. 要点；2. 结论；3. 待办；4. 风险；5. 负责人；6. 截止时间。没有信息的项目明确写“无”。")
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let scenes = try container.decodeIfPresent([WeChatScene].self, forKey: .scenes) {
            self.scenes = scenes
            defaultSceneID = try container.decodeIfPresent(String.self, forKey: .defaultSceneID)
            attachToForwards = try container.decodeIfPresent(Bool.self, forKey: .attachToForwards) ?? false
            installOfficialScenes()
            normalize()
            return
        }

        // The old attached-prompt blob had no `scenes` key. Convert each prompt
        // into a scene and keep the surface switches and selection.
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let prompts = try legacy.decodeIfPresent([LegacyPrompt].self, forKey: .prompts) ?? []
        let converted = prompts.enumerated().map { index, prompt in
            WeChatScene(
                id: prompt.id.uuidString,
                name: prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? L10n.format("原 Prompt %d", index + 1)
                    : L10n.format("原 Prompt %d", index + 1),
                summary: L10n.text("由旧版附加 Prompt 迁移。"),
                instruction: prompt.text,
                outputSpec: Self.standardOutputSpec,
                enabled: true,
                packageVersion: "1.0.0",
                author: "",
                applicability: ""
            )
        }
        if converted.isEmpty {
            self = Self.makeDefault()
            return
        }
        scenes = Self.starterScenes + converted
        let selected = try legacy.decodeIfPresent(UUID.self, forKey: .selectedID)?.uuidString
        defaultSceneID = scenes.contains(where: { $0.id == selected }) ? selected : converted.first?.id
        attachToForwards = try container.decodeIfPresent(Bool.self, forKey: .attachToForwards) ?? false
        normalize()
    }

    public mutating func installOfficialScenes() {
        let existing = Set(scenes.map(\.id))
        scenes.append(contentsOf: Self.starterScenes.filter { !existing.contains($0.id) })
        for starter in Self.starterScenes {
            guard let index = scenes.firstIndex(where: { $0.id == starter.id && $0.isOfficial }) else { continue }
            // Official scenes are read-only templates, so their prompt and skill
            // wiring follow the shipped version rather than a stale stored copy.
            scenes[index].compatibleAgents = starter.compatibleAgents
            scenes[index].instruction = starter.instruction
            scenes[index].outputSpec = starter.outputSpec
            scenes[index].requiredSkillIDs = starter.requiredSkillIDs
        }
        for index in scenes.indices {
            SkillId.migrate(&scenes[index])
        }
    }

    public var enabledScenes: [WeChatScene] {
        scenes.filter(\.enabled)
    }

    public func scene(id: String?) -> WeChatScene? {
        guard let id else { return nil }
        return scenes.first { $0.id == id && $0.enabled }
    }

    /// Returns enabled scenes in library order, regardless of binding order.
    public func scenes(ids: [String]) -> [WeChatScene] {
        let ids = Set(ids)
        return scenes.filter { $0.enabled && ids.contains($0.id) }
    }

    public func defaultScene() -> WeChatScene? {
        scene(id: defaultSceneID)
    }

    public mutating func add(_ scene: WeChatScene) {
        scenes.append(scene)
        normalize()
    }

    public mutating func remove(id: String) {
        scenes.removeAll { $0.id == id }
        normalize()
    }

    public mutating func replace(_ scene: WeChatScene) {
        guard let index = scenes.firstIndex(where: { $0.id == scene.id }) else {
            add(scene)
            return
        }
        let enabled = scenes[index].enabled
        var updated = scene
        updated.enabled = enabled
        scenes[index] = updated
        normalize()
    }

    public func copiedAsUserTask(_ scene: WeChatScene) -> WeChatScene {
        WeChatScene(
            name: L10n.format("%@ 副本", scene.name),
            summary: scene.summary,
            instruction: scene.instruction,
            outputSpec: scene.outputSpec,
            keywords: scene.keywords,
            enabled: true,
            packageVersion: scene.packageVersion,
            author: "",
            applicability: scene.applicability,
            requiredSkillIDs: scene.requiredSkillIDs,
            compatibleAgents: scene.compatibleAgents,
            isOfficial: false
        )
    }

    private mutating func normalize() {
        var seen = Set<String>()
        scenes = scenes.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        if !scenes.contains(where: { $0.id == defaultSceneID && $0.enabled }) {
            defaultSceneID = nil
        }
    }

    private struct LegacyPrompt: Decodable {
        let id: UUID
        let text: String
    }

    private enum CodingKeys: String, CodingKey {
        case scenes
        case defaultSceneID
        case attachToForwards
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case prompts
        case selectedID
    }
}

public struct GroupMemory: Codable, Hashable, Sendable {
    public var displayName: String
    public var boundSceneIDs: [String]
    public var lastSceneID: String?
    public var lastSummaryAt: Date?
    public var senders: Set<String>
    public var updatedAt: Date

    public init(
        displayName: String,
        boundSceneIDs: [String] = [],
        lastSceneID: String? = nil,
        lastSummaryAt: Date? = nil,
        senders: Set<String> = [],
        updatedAt: Date = Date()
    ) {
        self.displayName = displayName
        var seen = Set<String>()
        self.boundSceneIDs = boundSceneIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
        self.lastSceneID = lastSceneID
        self.lastSummaryAt = lastSummaryAt
        self.senders = senders
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayName = try container.decode(String.self, forKey: .displayName)
        if let ids = try container.decodeIfPresent([String].self, forKey: .boundSceneIDs) {
            var seen = Set<String>()
            boundSceneIDs = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        } else if let id = try container.decodeIfPresent(String.self, forKey: .boundSceneID) {
            boundSceneIDs = [id]
        } else {
            boundSceneIDs = []
        }
        lastSceneID = try container.decodeIfPresent(String.self, forKey: .lastSceneID)
        lastSummaryAt = try container.decodeIfPresent(Date.self, forKey: .lastSummaryAt)
        senders = try container.decodeIfPresent(Set<String>.self, forKey: .senders) ?? []
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(boundSceneIDs, forKey: .boundSceneIDs)
        try container.encodeIfPresent(lastSceneID, forKey: .lastSceneID)
        try container.encodeIfPresent(lastSummaryAt, forKey: .lastSummaryAt)
        try container.encode(senders, forKey: .senders)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case displayName
        case boundSceneIDs
        case boundSceneID
        case lastSceneID
        case lastSummaryAt
        case senders
        case updatedAt
    }

    public static func advancing(
        _ existing: GroupMemory?,
        displayName: String,
        sceneID: String,
        senders: Set<String>,
        end: Date?,
        at: Date = Date()
    ) -> GroupMemory {
        var memory = existing ?? GroupMemory(displayName: displayName)
        memory.lastSceneID = sceneID
        if let end, memory.lastSummaryAt == nil || end > memory.lastSummaryAt! {
            memory.lastSummaryAt = end
        }
        memory.senders.formUnion(senders)
        if memory.senders.count > 200 {
            memory.senders = Set(memory.senders.prefix(200))
        }
        memory.updatedAt = at
        return memory
    }
}

public enum GroupName {
    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    public static func normalizeSender(_ raw: String) -> String {
        normalize(raw)
    }
}

public enum GroupTitleParser {
    public struct Title: Equatable, Sendable {
        public let name: String
        public let memberCount: Int?

        public init(name: String, memberCount: Int?) {
            self.name = name
            self.memberCount = memberCount
        }
    }

    /// 识别出的一行字和它在标题截图里的位置（Vision 的归一化坐标：x 从左到右，y 从下到上）。
    public struct Line: Equatable, Sendable {
        public let text: String
        public let minX: Double
        public let midY: Double

        public init(text: String, minX: Double, midY: Double) {
            self.text = text
            self.minX = minX
            self.midY = midY
        }
    }

    /// 像不像一个群名或聊天人。看图识字读微信标题栏时，会把消息正文、聊天列表里的时间、
    /// 搜索框、窗口交通灯/右上角图标也读进来（曾把「NO_PROXY=localhost,…」「18:39」「11月19日 21:13」
    /// 「〇〇•」当成群名），这类行一律不要。
    public static func isPlausibleName(_ raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 30 else { return false }
        if name.contains(where: \.isNewline) { return false }
        if let first = name.first, "-•*#>·`".contains(first) { return false }
        let sentenceMarks: Set<Character> = ["=", "；", ";", "。", "：", "`", "|"]
        if name.contains(where: sentenceMarks.contains) { return false }
        if isLikelyWindowIconNoise(name) { return false }
        // 至少要有一个真正的字母或汉字（排除「•••」「…」「〇〇•」这类符号/圆圈图标；
        // 注意 Unicode「〇」U+3007 的 Character.isLetter 为 true，不能单靠它通过）。
        guard containsRealLetter(name) else { return false }
        return !isTimestamp(name) && !isSearchField(name)
    }

    /// 是否包含除圆圈零「〇」（U+3007，Unicode 分类为 letterNumber）之外的真实字母或汉字。
    private static func containsRealLetter(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            guard scalar.value != 0x3007 else { return false }
            return Character(scalar).isLetter
        }
    }

    /// 微信窗口左上角红黄绿三个交通灯按钮或右上角图标，经常被 Vision OCR 误识别为
    /// 「〇〇•」「OO•」「oO•」「OOO」「○●•」等圆圈/圆点组合。
    static func isLikelyWindowIconNoise(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }

        let dotOrCircleScalars: Set<Unicode.Scalar> = [
            "•", "·", "○", "●", "◦", "◯", "〇", "◉", "◎", "◌", "●", "…", "."
        ]
        let circleLikeASCII: Set<Unicode.Scalar> = ["o", "O", "0"]

        var hasDotOrCircle = false
        var nonSpaceCount = 0
        var allCircleOrDot = true
        var allASCIIO = true

        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            nonSpaceCount += 1
            let isDotOrCircle = dotOrCircleScalars.contains(scalar)
            let isASCIIO = circleLikeASCII.contains(scalar)
            if isDotOrCircle { hasDotOrCircle = true }
            if !isDotOrCircle && !isASCIIO { allCircleOrDot = false }
            if scalar != "o" && scalar != "O" { allASCIIO = false }
        }

        guard nonSpaceCount > 0 else { return true }
        // 只要出现圆圈/圆点符号且剩余字符全都是 o/O/0/圆圈/圆点（如「〇〇•」「OO•」「O•」），必为图标噪点。
        if hasDotOrCircle && allCircleOrDot { return true }
        // 三个及以上连续的 o/O（如「OOO」），高度疑似三颗窗口交通灯圆点误识别。
        if allASCIIO && nonSpaceCount >= 3 { return true }
        return false
    }

    /// 「18:39」「10.00」「11月19日 21:13」「昨天 08:05」「星期三」「2026/12/13」这类时间。
    static func isTimestamp(_ text: String) -> Bool {
        let patterns = [
            #"^\d{1,2}[:：.]\d{2}$"#,
            #"^(\d{2,4}年)?\d{1,2}月\d{1,2}日(\s*\d{1,2}[:：.]\d{2})?$"#,
            #"^(昨天|前天|今天|星期.|周.)(\s*\d{1,2}[:：.]\d{2})?$"#,
            #"^\d{2,4}[/\-.]\d{1,2}[/\-.]\d{1,2}(\s*\d{1,2}[:：.]\d{2})?$"#,
            #"^(上午|下午|晚上|凌晨|中午)\s*\d{1,2}[:：.]\d{2}$"#,
        ]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// 微信左上角的搜索框：「搜索」「Q 搜索」「Search」。
    static func isSearchField(_ text: String) -> Bool {
        let stripped = text.replacingOccurrences(of: #"^[Qq🔍]\s*"#, with: "", options: .regularExpression)
        return ["搜索", "Search", "search"].contains(stripped)
    }

    /// 只有文字、没有位置时（测试和旧调用）：带「(人数)」的行优先，否则取最长的像名字的一行。
    public static func parse(_ lines: [String]) -> Title? {
        let candidates = lines.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        if let counted = candidates.lazy.compactMap(countedTitle).first { return counted }
        var best: String?
        for line in candidates where isPlausibleName(line) && (best == nil || line.count > best!.count) {
            best = line
        }
        return best.map { Title(name: $0, memberCount: nil) }
    }

    /// 带位置时：微信 4 的聊天标题总在截图最上面一排、聊天列表右边；同一排左边是搜索框，
    /// 右边是图标，更左上角是红黄绿交通灯圆点。只在标题栏那一排的主聊天区里找，
    /// 不让左上角交通灯噪点抬高顶部坐标，也不从下面的聊天列表、时间条、消息正文里挑最长的一行。
    /// 找不到像名字的，就返回 nil，交给调用方按已有目录、发送人或时间起名。
    public static func parse(_ lines: [Line]) -> Title? {
        let candidates = lines
            .map { Line(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), minX: $0.minX, midY: $0.midY) }
            .filter { !$0.text.isEmpty }
        guard !candidates.isEmpty else { return nil }

        // 排除最左上角红黄绿交通灯（minX < 0.08）和圆圈/圆点图标噪点后再确定标题栏的顶部高度，
        // 防止左上角「〇〇•」（midY ≈ 0.94）抬高 top 从而把真正的聊天标题行（midY ≈ 0.81）过滤掉。
        let headerReferenceLines = candidates.filter {
            $0.minX >= 0.08 && !isLikelyWindowIconNoise($0.text)
        }
        guard let top = headerReferenceLines.map(\.midY).max() else { return nil }

        // 主窗口左上角有搜索框（「Q 搜索」/「Search」）；若有搜索框，说明左侧是聊天列表，
        // 主聊天标题一定在搜索框右侧，进一步挡掉左侧边栏残留。
        let searchField = candidates
            .filter { $0.minX < 0.30 && isSearchField($0.text) }
            .min(by: { $0.minX < $1.minX })
        let minAllowedX = searchField.map { max(0.24, $0.minX + 0.15) } ?? 0.08

        // 右上角那一列（视频、更多）只有图标，标题不会从那里开始。
        let topRow = candidates
            .filter { $0.midY >= top - 0.1 && $0.minX >= minAllowedX && $0.minX < 0.85 }
            .sorted { $0.minX < $1.minX }

        if let counted = topRow.lazy.compactMap({ countedTitle($0.text) }).first { return counted }
        let names = topRow.filter { isPlausibleName($0.text) }
        guard let best = names.max(by: { $0.text.count < $1.text.count }) else { return nil }
        return Title(name: best.text, memberCount: nil)
    }

    /// 「华东客户群 (128)」「徐汇田径跳跃组（家长）（39）」→ 名字 + 人数。
    private static func countedTitle(_ line: String) -> Title? {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = try? NSRegularExpression(pattern: #"[（(]\s*(\d{1,5})\s*[)）]\s*$"#)
            .firstMatch(in: line, range: range),
            let full = Range(match.range(at: 0), in: line),
            let numberRange = Range(match.range(at: 1), in: line),
            let count = Int(line[numberRange])
        else { return nil }
        let name = String(line[..<full.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return isPlausibleName(name) ? Title(name: name, memberCount: count) : nil
    }
}

public enum SceneMatchSource: String, Equatable, Sendable {
    case binding
    case keyword
    case fingerprint
    case lastUsed
    case defaultScene
    case none
}

public struct SceneResolution: Equatable, Sendable {
    public let scenes: [WeChatScene]
    public let groupName: String?
    public let usedFingerprint: Bool
    public let source: SceneMatchSource

    public init(
        scenes: [WeChatScene],
        groupName: String?,
        usedFingerprint: Bool,
        source: SceneMatchSource
    ) {
        self.scenes = scenes
        self.groupName = groupName
        self.usedFingerprint = usedFingerprint
        self.source = source
    }

    public var scene: WeChatScene? { scenes.first }
}

public enum SceneResolver {
    public static func resolve(
        groupName: String?,
        settings: SceneSettings,
        memories: [String: GroupMemory],
        senders: Set<String> = [],
        allowDefault: Bool = true
    ) -> SceneResolution {
        let normalized = groupName.map(GroupName.normalize)
        if let normalized, let memory = memories[normalized] {
            let scenes = settings.scenes(ids: memory.boundSceneIDs)
            if !scenes.isEmpty {
                return SceneResolution(
                    scenes: scenes,
                    groupName: memory.displayName,
                    usedFingerprint: false,
                    source: .binding
                )
            }
            if let scene = keywordMatch(displayName: memory.displayName, settings: settings) {
                return SceneResolution(
                    scenes: [scene],
                    groupName: memory.displayName,
                    usedFingerprint: false,
                    source: .keyword
                )
            }
        }

        if let groupName, let scene = keywordMatch(displayName: groupName, settings: settings) {
            return SceneResolution(scenes: [scene], groupName: groupName, usedFingerprint: false, source: .keyword)
        }

        if !senders.isEmpty, let key = GroupFingerprint.match(senders: senders, memories: memories),
           let memory = memories[key] {
            let scenes = settings.scenes(ids: memory.boundSceneIDs)
            if !scenes.isEmpty {
                return SceneResolution(
                    scenes: scenes,
                    groupName: memory.displayName,
                    usedFingerprint: true,
                    source: .fingerprint
                )
            }
            if let scene = settings.scene(id: memory.lastSceneID) {
                return SceneResolution(
                    scenes: [scene],
                    groupName: memory.displayName,
                    usedFingerprint: true,
                    source: .lastUsed
                )
            }
            if let scene = keywordMatch(displayName: memory.displayName, settings: settings) {
                return SceneResolution(
                    scenes: [scene],
                    groupName: memory.displayName,
                    usedFingerprint: true,
                    source: .keyword
                )
            }
        }

        if let normalized, let memory = memories[normalized],
           let scene = settings.scene(id: memory.lastSceneID) {
            return SceneResolution(
                scenes: [scene],
                groupName: memory.displayName,
                usedFingerprint: false,
                source: .lastUsed
            )
        }

        let fallback = allowDefault ? settings.defaultScene() : nil
        return SceneResolution(
            scenes: fallback.map { [$0] } ?? [],
            groupName: groupName,
            usedFingerprint: false,
            source: fallback == nil ? .none : .defaultScene
        )
    }

    private static func keywordMatch(displayName: String, settings: SceneSettings) -> WeChatScene? {
        let name = GroupName.normalize(displayName)
        var best: (scene: WeChatScene, length: Int)?
        for scene in settings.enabledScenes {
            for raw in scene.keywords {
                let keyword = GroupName.normalize(raw)
                guard !keyword.isEmpty, name.contains(keyword) else { continue }
                if best == nil || keyword.count > best!.length {
                    best = (scene, keyword.count)
                }
            }
        }
        return best?.scene
    }
}

public enum GroupFingerprint {
    public static let minimumSenderCount = 2
    public static let scoreThreshold = 0.7

    public static func match(senders: Set<String>, memories: [String: GroupMemory]) -> String? {
        let current = Set(senders.map(GroupName.normalizeSender).filter { !$0.isEmpty })
        guard current.count >= minimumSenderCount else { return nil }

        var best: (key: String, score: Double)?
        var tied = false
        for (key, memory) in memories {
            let known = Set(memory.senders.map(GroupName.normalizeSender).filter { !$0.isEmpty })
            guard known.count >= minimumSenderCount else { continue }
            let overlap = current.intersection(known).count
            let smaller = min(current.count, known.count)
            let score = Double(overlap) / Double(smaller)
            guard score >= scoreThreshold else { continue }
            if best == nil || score > best!.score {
                best = (key, score)
                tied = false
            } else if score == best!.score {
                tied = true
            }
        }
        return tied ? nil : best?.key
    }
}

public enum ScenePrompt {
    /// - Parameter skills: Resolves each `{{skill:id}}` for the destination.
    ///   Nil (no skill library available) still renders every reference,
    ///   naming skills by id.
    public static func render(
        scene: WeChatScene,
        previousSummaryAt: Date?,
        currentEnd: Date? = nil,
        skills: SkillRenderContext? = nil,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String? {
        let context = skills ?? SkillRenderContext(agent: nil) { id in
            SkillResolution(id: id, displayName: id, mode: .missing)
        }
        let instruction = SkillReference.replace(scene.instruction, render: context.phrase)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let output = SkillReference.replace(scene.outputSpec, render: context.phrase)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty || !output.isEmpty else { return nil }

        var parts: [String] = []
        if !instruction.isEmpty { parts.append(instruction) }
        if !output.isEmpty { parts.append(L10n.format("输出规范：\n%@", output)) }
        // Inline references already carry their phrase; declared-only skills
        // (official or legacy scenes) get listed under 技能要求. An all-inline
        // scene emits no section at all.
        let inline = Set(SkillReference.parse(scene.instruction) + SkillReference.parse(scene.outputSpec))
        var seen = Set<String>()
        let listed = scene.requiredSkillIDs
            .filter { !inline.contains($0) }
            .filter { seen.insert($0).inserted }
            .map { L10n.format("- 使用%@", context.phrase($0)) }
        if !listed.isEmpty {
            parts.append(([L10n.text("技能要求：")] + listed).joined(separator: "\n"))
        }
        if let previousSummaryAt, let currentEnd, currentEnd > previousSummaryAt {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            parts.append(L10n.format("续聊要求：只处理 %@ 之后的新消息，不要重复上次已经总结过的内容。", formatter.string(from: previousSummaryAt)))
        }
        return parts.joined(separator: "\n\n")
    }
}
