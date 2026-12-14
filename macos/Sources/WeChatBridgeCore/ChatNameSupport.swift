import Foundation

/// 持久化记住「自动识别名 → 用户确认/归并后的会话名」的映射。
/// 例如自动识别出「〇〇•」或「甲与乙的聊天」，用户改成/归并到「西瓜虫」后，
/// 下次再遇到同一个自动识别名时，确认框会自动预填「西瓜虫」。
public struct ChatNameAliases: Codable, Equatable, Sendable {
    public private(set) var mappings: [String: String]

    public init(mappings: [String: String] = [:]) {
        var cleaned: [String: String] = [:]
        for (rawKey, rawValue) in mappings {
            let key = GroupName.normalize(rawKey)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty, key != GroupName.normalize(value) else { continue }
            cleaned[key] = value
        }
        self.mappings = cleaned
    }

    public var isEmpty: Bool { mappings.isEmpty }
    public var count: Int { mappings.count }

    /// 按自动识别出的原始名称查找对应的目标会话名（支持防循环的多跳解析）。
    public func resolve(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let start = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !start.isEmpty else { return nil }

        var current = start
        var visited: Set<String> = [GroupName.normalize(start)]
        var resolved: String?

        for _ in 0..<4 {
            let key = GroupName.normalize(current)
            guard let next = mappings[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !next.isEmpty
            else {
                break
            }
            resolved = next
            let nextKey = GroupName.normalize(next)
            if !visited.insert(nextKey).inserted {
                break
            }
            current = next
        }
        return resolved
    }

    /// 记录一次「自动识别名 → 用户确认名」的映射；若用户改回了原名，则清除旧映射。
    /// 一次性时间戳兜底名（如「微信聊天-20261213-1830」）不会作为别名源写入。
    public mutating func record(detected: String?, confirmed: String) {
        guard let detected = detected?.trimmingCharacters(in: .whitespacesAndNewlines),
              !detected.isEmpty
        else { return }
        let target = confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        guard !Self.isTransientFallbackName(detected) else { return }

        let key = GroupName.normalize(detected)
        let targetKey = GroupName.normalize(target)
        guard !key.isEmpty, !targetKey.isEmpty else { return }

        if key == targetKey {
            mappings.removeValue(forKey: key)
        } else {
            mappings[key] = target
        }
    }

    /// 判断是否为一次性时间戳兜底名（例如「微信聊天-20261213-1830」「WeChat Chat-20261213-1830」）。
    public static func isTransientFallbackName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(
            of: #"^(微信聊天|WeChat Chat)-\d{8}-\d{4}$"#,
            options: .regularExpression
        ) != nil
    }
}

/// 知识库根目录下已存在的一个聊天文件夹。
public struct KnowledgeBaseFolder: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let url: URL
    public let modifiedAt: Date
    public let hasNote: Bool

    public init(name: String, url: URL, modifiedAt: Date, hasNote: Bool) {
        self.name = name
        self.url = url
        self.modifiedAt = modifiedAt
        self.hasNote = hasNote
    }
}

/// 扫描并过滤目标知识库根目录（如 `~/Documents/微信流/`）下已有的聊天文件夹。
public enum KnowledgeBaseFolders {
    public static func list(folderPath: String, subfolder: String) -> [KnowledgeBaseFolder] {
        let root = KnowledgeDelivery.rootDirectory(folderPath: folderPath, subfolder: subfolder)
        return list(in: root)
    }

    public static func list(in root: URL) -> [KnowledgeBaseFolder] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isPackageKey,
                .isHiddenKey,
                .contentModificationDateKey,
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var folders: [KnowledgeBaseFolder] = []
        folders.reserveCapacity(entries.count)

        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: [
                .isDirectoryKey,
                .isPackageKey,
                .isHiddenKey,
                .contentModificationDateKey,
            ]),
                values.isDirectory == true,
                values.isPackage != true,
                values.isHidden != true
            else { continue }

            let name = entry.lastPathComponent
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }

            let noteURL = entry.appendingPathComponent(name + ".md", isDirectory: false)
            let hasNote = fm.fileExists(atPath: noteURL.path)
            let dirDate = values.contentModificationDate ?? .distantPast
            let noteDate = hasNote
                ? ((try? noteURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                : .distantPast
            let modifiedAt = max(dirDate, noteDate)

            folders.append(KnowledgeBaseFolder(
                name: name,
                url: entry,
                modifiedAt: modifiedAt,
                hasNote: hasNote
            ))
        }

        return folders.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 输入关键字时实时过滤已有文件夹，并按「完全匹配 → 前缀匹配 → 包含匹配 → 最近修改时间倒序」排列。
    public static func filter(
        _ folders: [KnowledgeBaseFolder],
        query: String
    ) -> [KnowledgeBaseFolder] {
        let needle = GroupName.normalize(query)
        guard !needle.isEmpty else { return folders }

        var ranked: [(rank: Int, index: Int, folder: KnowledgeBaseFolder)] = []
        for (index, folder) in folders.enumerated() {
            let candidate = GroupName.normalize(folder.name)
            if candidate == needle {
                ranked.append((0, index, folder))
            } else if candidate.hasPrefix(needle) {
                ranked.append((1, index, folder))
            } else if candidate.contains(needle) {
                ranked.append((2, index, folder))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.index < rhs.index
        }
        return ranked.map(\.folder)
    }

    /// 判断给定的会话名在目标知识库里是否已经对应一个已有目录。
    public static func matchingFolder(
        for chatName: String,
        in folders: [KnowledgeBaseFolder]
    ) -> KnowledgeBaseFolder? {
        let trimmed = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalizedRaw = GroupName.normalize(trimmed)
        let normalizedSafe = GroupName.normalize(DisplayName.sanitize(trimmed))
        return folders.first { folder in
            let folderKey = GroupName.normalize(folder.name)
            return folderKey == normalizedRaw || folderKey == normalizedSafe
        }
    }
}

/// 导出前自动推导出的默认会话名及来源信息。
public struct ChatNameSuggestion: Equatable, Sendable {
    /// 建议预填在确认框里的会话名（或关闭确认框时直接使用的名字）。
    public let suggestedName: String
    /// 若用户修改了名字，应记录别名映射的源名称（一次性时间兜底名时为 nil）。
    public let aliasSource: String?
    /// 若本次预填命中了历史别名记忆，记录命中的原始名称。
    public let matchedAliasFrom: String?
    /// 建议名是否已经匹配到目标知识库里的已有聊天目录。
    public let matchedExistingFolder: Bool

    public init(
        suggestedName: String,
        aliasSource: String?,
        matchedAliasFrom: String?,
        matchedExistingFolder: Bool
    ) {
        self.suggestedName = suggestedName
        self.aliasSource = aliasSource
        self.matchedAliasFrom = matchedAliasFrom
        self.matchedExistingFolder = matchedExistingFolder
    }
}

/// 结合「窗口自动识别 + 别名记忆 + 已有聊天文件夹 + 聊天记录参与者」算出最稳的默认会话名。
public enum ChatNameResolver {
    public static func suggest(
        detectedChatName: String?,
        transcript: WeChatNativeArchive.Transcript?,
        existingFolders: [KnowledgeBaseFolder],
        aliases: ChatNameAliases,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> ChatNameSuggestion {
        let rawDetected = detectedChatName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyDetected = (rawDetected?.isEmpty == false) ? rawDetected : nil

        // 1. 若原始识别名命中了历史别名记忆（即使它曾是历史误识别噪点），优先用记住的目标名。
        if let nonEmptyDetected, let mapped = aliases.resolve(nonEmptyDetected) {
            return makeSuggestion(
                suggestedName: mapped,
                aliasSource: nonEmptyDetected,
                matchedAliasFrom: nonEmptyDetected,
                existingFolders: existingFolders
            )
        }

        // 2. 自动识别名本身通过可信度校验，直接使用。
        if let nonEmptyDetected, GroupTitleParser.isPlausibleName(nonEmptyDetected) {
            return makeSuggestion(
                suggestedName: nonEmptyDetected,
                aliasSource: nonEmptyDetected,
                matchedAliasFrom: nil,
                existingFolders: existingFolders
            )
        }

        // 3. 自动识别为空或被判噪点：尝试结合聊天记录参与者与已有知识库目录推断。
        let participants = MarkdownNote.orderedParticipants(in: transcript)
        if !participants.isEmpty {
            let participantFallback = MarkdownNote.title(
                chatName: nil,
                transcript: transcript,
                archiveName: ""
            )

            // 3a. 若「甲与乙的聊天」这类参与者兜底名曾被用户归并过，直接命中记忆。
            if let mapped = aliases.resolve(participantFallback) {
                return makeSuggestion(
                    suggestedName: mapped,
                    aliasSource: participantFallback,
                    matchedAliasFrom: participantFallback,
                    existingFolders: existingFolders
                )
            }

            // 3b. 私聊/小群场景：若参与者里恰好有唯一一人在知识库已有同名文件夹
            // （例如私聊发送人是「我」和「西瓜虫」，知识库里只有「西瓜虫」），直接优先建议该目录。
            var matchedFolders: [KnowledgeBaseFolder] = []
            var seenFolderKeys = Set<String>()
            for participant in participants {
                if let folder = KnowledgeBaseFolders.matchingFolder(for: participant, in: existingFolders) {
                    let key = GroupName.normalize(folder.name)
                    if seenFolderKeys.insert(key).inserted {
                        matchedFolders.append(folder)
                    }
                }
            }
            if matchedFolders.count == 1 {
                return makeSuggestion(
                    suggestedName: matchedFolders[0].name,
                    aliasSource: participantFallback,
                    matchedAliasFrom: nil,
                    existingFolders: existingFolders
                )
            }

            return makeSuggestion(
                suggestedName: participantFallback,
                aliasSource: participantFallback,
                matchedAliasFrom: nil,
                existingFolders: existingFolders
            )
        }

        // 4. 既没读到标题、也没有解析出发送人：用时间戳兜底，绝不把「Zip归档」当聊天名。
        let fallback = HaiyinHandoff.exportChatName(
            groupName: nil,
            senders: [],
            now: now,
            timeZone: timeZone
        ) ?? L10n.text("微信聊天")
        return makeSuggestion(
            suggestedName: fallback,
            aliasSource: nil,
            matchedAliasFrom: nil,
            existingFolders: existingFolders
        )
    }

    /// 从本次导出的文件列表中提取第一份可解析的微信原生聊天记录（用于标题兜底和参与者匹配）。
    public static func firstTranscript(
        in urls: [URL],
        timeZone: TimeZone = .current
    ) -> WeChatNativeArchive.Transcript? {
        for url in urls where url.pathExtension.lowercased() == "zip" {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let transcript = try? WeChatNativeArchive.transcript(data, timeZone: timeZone)
            else { continue }
            return transcript
        }
        return nil
    }

    private static func makeSuggestion(
        suggestedName: String,
        aliasSource: String?,
        matchedAliasFrom: String?,
        existingFolders: [KnowledgeBaseFolder]
    ) -> ChatNameSuggestion {
        ChatNameSuggestion(
            suggestedName: suggestedName,
            aliasSource: aliasSource,
            matchedAliasFrom: matchedAliasFrom,
            matchedExistingFolder: KnowledgeBaseFolders.matchingFolder(
                for: suggestedName,
                in: existingFolders
            ) != nil
        )
    }
}
