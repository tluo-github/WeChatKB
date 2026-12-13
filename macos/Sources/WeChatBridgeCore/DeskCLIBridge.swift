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

    public static func matching(_ action: ShareAction) -> DeskTool? {
        AgentID.matching(action).map(matching)
    }
}

/// `desk-cli start ... --json` 返回的新建会话信息。
public struct DeskStartResult: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var tool: String
    public var path: String
    public var project: String?
    public var sessionId: String?

    public init(
        id: String,
        name: String,
        tool: String,
        path: String,
        project: String? = nil,
        sessionId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.tool = tool
        self.path = path
        self.project = project
        self.sessionId = sessionId
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let decodedName = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        id = decodedID.isEmpty ? decodedName : decodedID
        name = decodedName.isEmpty ? decodedID : decodedName
        tool = try container.decodeIfPresent(String.self, forKey: .tool) ?? ""
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        project = try container.decodeIfPresent(String.self, forKey: .project)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }
}

/// `desk-cli start` 执行结果判定。
public struct DeskStartEvaluation: Equatable, Sendable {
    public let succeeded: Bool
    public let result: DeskStartResult?
    public let message: String?
    public let iTermNotRunning: Bool

    public init(
        succeeded: Bool,
        result: DeskStartResult? = nil,
        message: String? = nil,
        iTermNotRunning: Bool = false
    ) {
        self.succeeded = succeeded
        self.result = result
        self.message = message
        self.iTermNotRunning = iTermNotRunning
    }
}

/// 与海印 `desk-cli` 对接的纯逻辑层（不直接启动子进程，便于单元测试且兼容应用扩展编译约束）。
public enum DeskCLIBridge {
    /// `desk-cli` 报告 iTerm2 未运行的约定退出码。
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

    /// 找出与导出 Markdown 同级且实际存在的 `attachments/` 目录（去重保序）。
    public static func attachmentDirectories(
        for fileURLs: [URL],
        directoryExists: (URL) -> Bool = { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
    ) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        for url in fileURLs where url.pathExtension.lowercased() == "md" {
            let attachments = url
                .deletingLastPathComponent()
                .appendingPathComponent(MarkdownNote.attachmentsDirectoryName, isDirectory: true)
            let standardized = attachments.standardizedFileURL.path
            if seen.insert(standardized).inserted, directoryExists(attachments) {
                result.append(attachments)
            }
        }
        return result
    }

    /// 为新开独立会话决定最合适的工作目录：
    /// - 单个聊天导出为 Markdown 时，直接进入该聊天目录（内含 `.md` 和 `attachments/`）；
    /// - 多个聊天或未导出 Markdown 时，使用知识库根目录。
    public static func workingDirectory(
        for fileURLs: [URL],
        fallbackFolderPath: String
    ) -> String {
        let mdParents = Set(
            fileURLs
                .filter { $0.pathExtension.lowercased() == "md" }
                .map { $0.deletingLastPathComponent().standardizedFileURL.path }
        )
        if mdParents.count == 1, let only = mdParents.first, !only.isEmpty {
            return only
        }
        let fallback = fallbackFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fallback.isEmpty {
            return fallback
        }
        if let firstParent = fileURLs.first?.deletingLastPathComponent().standardizedFileURL.path,
           !firstParent.isEmpty {
            return firstParent
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// 为新开的海印会话生成清晰好认的显示名（如 `微信·产品讨论群`）。
    public static func sessionDisplayName(chatName: String?) -> String {
        guard let raw = chatName else { return "微信流" }
        let cleaned = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "微信流" }
        let limited = cleaned.count > 20 ? String(cleaned.prefix(20)) + "…" : cleaned
        return "微信·\(limited)"
    }

    /// 拼装交给 `desk-cli start` 的开场任务内容：
    /// 压平换行成单行、不依赖换行排版，完整保留路径中的空格、单引号、全角符号与连续空格。
    public static func buildPayload(
        prompt: String?,
        fileURLs: [URL],
        attachmentDirectories: [URL] = []
    ) -> String {
        var segments: [String] = []

        if let flatPrompt = flattenToSingleLine(prompt), !flatPrompt.isEmpty {
            segments.append(flatPrompt)
        }

        let markdownURLs = fileURLs.filter { $0.pathExtension.lowercased() == "md" }
        let otherURLs = fileURLs.filter { $0.pathExtension.lowercased() != "md" }

        if !markdownURLs.isEmpty {
            let formatted = markdownURLs.map { formatCodeSpan($0.path) }.joined(separator: "、")
            segments.append("Markdown 文件：\(formatted)")
        }
        if !otherURLs.isEmpty {
            let formatted = otherURLs.map { formatCodeSpan($0.path) }.joined(separator: "、")
            segments.append("文件：\(formatted)")
        }
        if !attachmentDirectories.isEmpty {
            let formatted = attachmentDirectories.map { formatCodeSpan($0.path) }.joined(separator: "、")
            segments.append("附件目录：\(formatted)")
        }

        if segments.isEmpty {
            return ""
        }
        if flattenToSingleLine(prompt) == nil {
            return "请阅读微信流导出的聊天记录：" + segments.joined(separator: " ｜ ")
        }
        return segments.joined(separator: " ｜ ")
    }

    /// 拼装传给 `Process` 的 `desk-cli start` 参数数组（直接走 `argv`，避免 shell 拆分）。
    public static func startArguments(
        agent: AgentID,
        projectPath: String,
        displayName: String,
        openingTask: String
    ) -> [String] {
        var args = [
            "start",
            DeskTool.matching(agent).rawValue,
            "--project",
            projectPath,
            "--role",
            "none",
            "--name",
            displayName,
            "--json",
        ]
        let trimmedTask = openingTask.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTask.isEmpty {
            args.append("--")
            args.append(trimmedTask)
        }
        return args
    }

    /// 拼装 `desk-cli focus <成员ID>` 参数数组。
    public static func focusArguments(target: String) -> [String] {
        ["focus", target]
    }

    /// 判定 `desk-cli start --json` 的执行结果。
    public static func evaluateStartResult(
        exitCode: Int32,
        stdout: String,
        stderr: String
    ) -> DeskStartEvaluation {
        let combined = [stderr, stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        let iTermDown = exitCode == iTermNotRunningExitCode
            || combined.contains("iTerm2 没开")
            || combined.contains("iTerm2 未运行")
            || combined.contains("iTerm 未运行")

        if exitCode == 0 {
            let trimmedOut = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedOut.isEmpty,
               let parsed = try? JSONDecoder().decode(DeskStartResult.self, from: Data(trimmedOut.utf8)) {
                return DeskStartEvaluation(succeeded: true, result: parsed)
            }
            return DeskStartEvaluation(succeeded: true)
        }

        let detail = extractFailureLine(stderr: stderr, stdout: stdout)
        return DeskStartEvaluation(
            succeeded: false,
            result: nil,
            message: detail,
            iTermNotRunning: iTermDown
        )
    }

    // MARK: - Helpers

    private static func flattenToSingleLine(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// 用反引号包裹路径，完整保留空格、单引号、全角符号和连续空格；
    /// 若路径本身包含反引号，则自动升级为更长的反引号围栏。
    private static func formatCodeSpan(_ path: String) -> String {
        var fence = "`"
        while path.contains(fence) {
            fence.append("`")
        }
        let needsPadding = path.hasPrefix("`") || path.hasSuffix("`")
        if needsPadding {
            return "\(fence) \(path) \(fence)"
        }
        return "\(fence)\(path)\(fence)"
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
