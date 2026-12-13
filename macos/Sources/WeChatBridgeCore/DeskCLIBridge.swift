import Foundation

/// 海印 `desk-cli` 对应的 AI 工具标识。
public enum DeskTool: String, Codable, Hashable, CaseIterable, Sendable {
    case claude
    case codex
    case agy

    public static func matching(_ agent: AgentID) -> DeskTool {
        switch agent {
        case .codex: return .codex
        case .claudeCode: return .claude
        case .agy: return .agy
        }
    }
}

/// 「到海印处理」时要不要弹出海印的技能选择面板（对应 `desk-cli inbox --pick`）。
public enum HaiyinSkillPicking: String, Codable, CaseIterable, Hashable, Sendable {
    /// 从不弹：交给海印的群名记忆，记忆没有就让 AI 自己选。
    case never
    /// 新群才弹：群名记忆命中就直接用，没命中才弹面板（`--pick new`）。
    case newChat
    /// 每次都弹（`--pick`）。
    case always

    public static let `default`: HaiyinSkillPicking = .newChat

    public var arguments: [String] {
        switch self {
        case .never: return []
        case .newChat: return ["--pick", "new"]
        case .always: return ["--pick"]
        }
    }
}

/// 海印定下技能的方式（`desk-cli inbox --json` 的 `skillSource`）。
public enum HaiyinSkillSource: String, Codable, Hashable, Sendable {
    case specified
    case picked
    case memory
    case auto
}

/// 通过 `--meta` 交给海印的聊天信息；字段都可缺，时间用带时区的 ISO 8601。
public struct HaiyinInboxMeta: Codable, Equatable, Sendable {
    public struct TimeRange: Codable, Equatable, Sendable {
        public var start: String?
        public var end: String?

        public init(start: String? = nil, end: String? = nil) {
            self.start = start
            self.end = end
        }
    }

    public var chat: String?
    public var timeRange: TimeRange?
    public var senders: [String]?
    public var messageCount: Int?

    public init(
        chat: String?,
        start: Date? = nil,
        end: Date? = nil,
        senders: [String] = [],
        messageCount: Int? = nil,
        timeZone: TimeZone = .current
    ) {
        self.chat = chat
        if start != nil || end != nil {
            timeRange = TimeRange(
                start: start.map { Self.iso8601($0, timeZone: timeZone) },
                end: end.map { Self.iso8601($0, timeZone: timeZone) }
            )
        } else {
            timeRange = nil
        }
        self.senders = senders.isEmpty ? nil : senders.sorted()
        self.messageCount = messageCount
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func iso8601(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// `desk-cli inbox --json` 的返回结果。
public struct DeskInboxResult: Decodable, Equatable, Sendable {
    public var ok: Bool
    public var pending: Bool
    public var agent: String?
    public var skill: String?
    public var skillSource: HaiyinSkillSource?
    public var workspace: String?
    public var inboxDir: String?
    public var member: String?
    public var warnings: [String]
    public var error: String?

    public init(
        ok: Bool,
        pending: Bool = false,
        agent: String? = nil,
        skill: String? = nil,
        skillSource: HaiyinSkillSource? = nil,
        workspace: String? = nil,
        inboxDir: String? = nil,
        member: String? = nil,
        warnings: [String] = [],
        error: String? = nil
    ) {
        self.ok = ok
        self.pending = pending
        self.agent = agent
        self.skill = skill
        self.skillSource = skillSource
        self.workspace = workspace
        self.inboxDir = inboxDir
        self.member = member
        self.warnings = warnings
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok, pending, agent, skill, skillSource, workspace, inboxDir, member, warnings, error, message
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decode(Bool.self, forKey: .ok)
        pending = (try? container.decodeIfPresent(Bool.self, forKey: .pending)) ?? false
        agent = try? container.decodeIfPresent(String.self, forKey: .agent)
        skill = (try? container.decodeIfPresent(String.self, forKey: .skill)).flatMap(Self.nonEmpty)
        // 不认识的取值当作没给，不让整条结果解析失败。
        skillSource = (try? container.decodeIfPresent(String.self, forKey: .skillSource))
            .flatMap { $0.flatMap(HaiyinSkillSource.init(rawValue:)) }
        workspace = try? container.decodeIfPresent(String.self, forKey: .workspace)
        inboxDir = try? container.decodeIfPresent(String.self, forKey: .inboxDir)
        member = (try? container.decodeIfPresent(String.self, forKey: .member)).flatMap(Self.nonEmpty)
        warnings = ((try? container.decodeIfPresent([String].self, forKey: .warnings)) ?? nil)?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []
        let errorText = (try? container.decodeIfPresent(String.self, forKey: .error)).flatMap(Self.nonEmpty)
        let messageText = (try? container.decodeIfPresent(String.self, forKey: .message)).flatMap(Self.nonEmpty)
        error = errorText ?? messageText
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// `desk-cli inbox` 执行结果判定。
public struct DeskInboxEvaluation: Equatable, Sendable {
    public let succeeded: Bool
    public let result: DeskInboxResult?
    public let message: String?
    public let iTermNotRunning: Bool

    public init(
        succeeded: Bool,
        result: DeskInboxResult? = nil,
        message: String? = nil,
        iTermNotRunning: Bool = false
    ) {
        self.succeeded = succeeded
        self.result = result
        self.message = message
        self.iTermNotRunning = iTermNotRunning
    }

    /// 海印收下材料、正在等站长在面板里点选技能。
    public var isPending: Bool { succeeded && result?.pending == true }
}

/// 与海印 `desk-cli` 对接的纯逻辑层（不直接启动子进程，便于单元测试且兼容应用扩展编译约束）。
public enum DeskCLIBridge {
    /// 交给海印时的来源标识。
    public static let inboxSource = "wechatflow"

    /// `desk-cli` 报告 iTerm2 没开、且自己也拉不起来的约定退出码。
    public static let iTermNotRunningExitCode: Int32 = 4

    /// 海印的 Bundle Identifier，用于通过系统查找安装位置。
    public static let haiyinBundleIdentifier = "local.luotao.desk"

    /// 依次查找海印的 `desk-cli`（去重保序）：
    /// 1. `~/.agent-desk/bin/desk-cli`（海印编译安装时自动建的软链）；
    /// 2. 额外传入的 App 包内 `Contents/MacOS/desk-cli`（例如通过 Bundle ID 定位到的海印）；
    /// 3. `/Applications/海印.app/Contents/MacOS/desk-cli`（DMG 拖进应用程序时的默认位置）；
    /// 4. `~/Applications/海印.app/Contents/MacOS/desk-cli`。
    public static func candidateExecutableURLs(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraAppBundleURLs: [URL] = []
    ) -> [URL] {
        let link = homeDirectory
            .appendingPathComponent(".agent-desk", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("desk-cli", isDirectory: false)
        let extraCLIs = extraAppBundleURLs.map {
            $0.appendingPathComponent("Contents/MacOS/desk-cli", isDirectory: false)
        }
        let standardApps = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true),
        ].map {
            $0.appendingPathComponent("海印.app", isDirectory: true)
                .appendingPathComponent("Contents/MacOS/desk-cli", isDirectory: false)
        }

        var result: [URL] = []
        var seen = Set<String>()
        for url in [link] + extraCLIs + standardApps {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                result.append(url)
            }
        }
        return result
    }

    /// 默认 `desk-cli` 可执行文件路径：取第一个存在且可执行的候选；都没有时返回软链路径。
    public static func defaultExecutableURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraAppBundleURLs: [URL] = [],
        isExecutable: (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) }
    ) -> URL {
        let candidates = candidateExecutableURLs(
            homeDirectory: homeDirectory,
            extraAppBundleURLs: extraAppBundleURLs
        )
        return candidates.first(where: isExecutable) ?? candidates[0]
    }

    /// 交给海印的文件：每个 `.md`，再加它同级 `attachments/`（图片等附件）和 `archives/`（原始微信导出包）
    /// 里的全部文件（含子目录，按路径排序）。海印收件时按公共前缀保留这两层，
    /// Markdown 里的图片链接和开头的原始导出包链接都不会断。
    public static func inboxFiles(
        markdownURLs: [URL],
        attachmentFiles: (URL) -> [URL] = DeskCLIBridge.regularFiles(under:)
    ) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        func add(_ url: URL) {
            if seen.insert(url.standardizedFileURL.path).inserted {
                result.append(url)
            }
        }
        for markdown in markdownURLs where markdown.pathExtension.lowercased() == "md" {
            add(markdown)
            for folder in [MarkdownNote.attachmentsDirectoryName, MarkdownNote.archivesDirectoryName] {
                let sibling = markdown
                    .deletingLastPathComponent()
                    .appendingPathComponent(folder, isDirectory: true)
                attachmentFiles(sibling)
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                    .forEach(add)
            }
        }
        return result
    }

    /// 目录下的全部普通文件（跳过隐藏文件；目录不存在时返回空）。
    /// 返回的路径一律以传入的 `directory` 原样开头（枚举器会把 `/var` 解析成 `/private/var`，
    /// 这里改写回来），海印才能按路径前缀认出它们和 `.md` 同级、保留 `attachments/` 这一层。
    public static func regularFiles(under directory: URL) -> [URL] {
        let resolvedRoot = directory.resolvingSymlinksInPath().standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(resolvedRoot + "/") else { continue }
            let relative = String(resolved.dropFirst(resolvedRoot.count + 1))
            files.append(directory.appendingPathComponent(relative, isDirectory: false))
        }
        return files
    }

    /// `--chat` 用的群名：优先读到的微信窗口标题，其次导出 Markdown 的文件名。
    public static func chatName(groupName: String?, markdownURLs: [URL]) -> String {
        let cleaned = (groupName ?? "")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
        if let stem = markdownURLs.first?.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines), !stem.isEmpty {
            return stem
        }
        return L10n.text("微信聊天")
    }

    /// 拼装传给 `Process` 的 `desk-cli inbox` 参数数组（直接走 `argv`，避免 shell 拆分）。
    public static func inboxArguments(
        chat: String,
        agent: AgentID,
        picking: HaiyinSkillPicking,
        metaPath: String?,
        files: [URL]
    ) -> [String] {
        var args = [
            "inbox",
            "--source", inboxSource,
            "--chat", chat,
            "--agent", DeskTool.matching(agent).rawValue,
        ]
        args += picking.arguments
        args.append("--json")
        if let metaPath, !metaPath.isEmpty {
            args += ["--meta", metaPath]
        }
        args.append("--")
        args += files.map(\.path)
        return args
    }

    /// 判定 `desk-cli inbox --json` 的执行结果。
    public static func evaluateInboxResult(
        exitCode: Int32,
        stdout: String,
        stderr: String
    ) -> DeskInboxEvaluation {
        let parsed = parseInboxJSON(stdout)
        let iTermDown = exitCode == iTermNotRunningExitCode

        if exitCode == 0 {
            if let parsed, !parsed.ok {
                return DeskInboxEvaluation(
                    succeeded: false,
                    result: parsed,
                    message: parsed.error ?? parsed.warnings.first ?? extractFailureLine(stderr: stderr, stdout: "")
                )
            }
            return DeskInboxEvaluation(succeeded: true, result: parsed)
        }

        let detail = parsed?.error
            ?? extractFailureLine(stderr: stderr, stdout: parsed == nil ? stdout : "")
        return DeskInboxEvaluation(
            succeeded: false,
            result: parsed,
            message: detail,
            iTermNotRunning: iTermDown
        )
    }

    /// 成功后给站长看的一句话：写明这次用了哪个技能、是怎么定的。
    public static func successSummary(for evaluation: DeskInboxEvaluation) -> String {
        guard let result = evaluation.result else {
            return L10n.text("已交给海印")
        }
        if result.pending {
            return L10n.text("已交给海印，请在海印里选技能")
        }
        guard let skill = result.skill else {
            return L10n.text("已在海印开好会话 · 让 AI 自己选技能")
        }
        switch result.skillSource {
        case .memory:
            return L10n.format("已在海印开好会话 · 技能：%@（按群记住的）", skill)
        case .picked:
            return L10n.format("已在海印开好会话 · 技能：%@（你选的）", skill)
        case .specified:
            return L10n.format("已在海印开好会话 · 技能：%@（指定）", skill)
        case .auto, nil:
            return L10n.format("已在海印开好会话 · 技能：%@", skill)
        }
    }

    // MARK: - Helpers

    /// 优先把整段输出当 JSON；不行就取最后一个以 `{` 开头的行（容忍前面夹杂的提示文字）。
    private static func parseInboxJSON(_ stdout: String) -> DeskInboxResult? {
        let decoder = JSONDecoder()
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let whole = try? decoder.decode(DeskInboxResult.self, from: Data(trimmed.utf8)) {
            return whole
        }
        if let start = trimmed.range(of: "\n{", options: .backwards) {
            let tail = String(trimmed[start.upperBound...])
            if let parsed = try? decoder.decode(DeskInboxResult.self, from: Data(("{" + tail).utf8)) {
                return parsed
            }
        }
        return nil
    }

    private static func extractFailureLine(stderr: String, stdout: String) -> String? {
        let stderrLines = nonEmptyLines(stderr)
        let stdoutLines = nonEmptyLines(stdout)
        if let flagged = (stderrLines + stdoutLines).first(where: {
            $0.contains("失败") || $0.contains("错误") || $0.contains("✗")
        }) {
            return flagged
        }
        return stderrLines.first ?? stdoutLines.last
    }

    private static func nonEmptyLines(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
