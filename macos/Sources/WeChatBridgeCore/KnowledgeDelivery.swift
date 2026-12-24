import Foundation

/// Writes WeChat archives into a local Markdown knowledge base, archived in a
/// dedicated folder per chat:
///
/// ```
/// <folderPath>/<subfolder>/<chatName>/
/// ├── <chatName>.md
/// └── attachments/     # unpacked images, videos, PDFs, documents
/// ```
///
/// Standard CommonMark links (`![img](attachments/...)`, `[doc](attachments/...)`)
/// ensure both humans and terminal CLI agents (Codex, Claude Code, agy) can read
/// the conversation and inspect its attachments directly without keeping the raw ZIP.
public enum KnowledgeDelivery {
    /// 一次知识库导出/增量合并的详细产出：供海印等调用方只交出 `.md`、本次新增附件与本次新增消息统计。
    public struct DeliveryResult: Equatable, Sendable {
        public let markdownURLs: [URL]
        public let addedAttachments: [URL]
        public let batchInsights: WeChatBatchInsights

        public init(
            markdownURLs: [URL],
            addedAttachments: [URL],
            batchInsights: WeChatBatchInsights
        ) {
            self.markdownURLs = markdownURLs
            self.addedAttachments = addedAttachments
            self.batchInsights = batchInsights
        }
    }

    public enum Failure: LocalizedError {
        case notConfigured
        case unreadableArchive

        public var errorDescription: String? {
            switch self {
            case .notConfigured: return L10n.text("还没有选择 Markdown 知识库文件夹。")
            case .unreadableArchive: return L10n.text("微信导出的文件无法读取，原始文件已保留。")
            }
        }
    }

    /// Exports one or more WeChat archives into `<folderPath>/<subfolder>/<chatName>/`.
    /// Multiple archives for the same chat merge incrementally into the same `.md`
    /// file with message deduplication.
    @discardableResult
    public static func deliver(
        urls: [URL],
        folderPath: String,
        subfolder: String,
        chatName: String?,
        sceneName: String?
    ) throws -> [URL] {
        try deliverDetailed(
            urls: urls,
            folderPath: folderPath,
            subfolder: subfolder,
            chatName: chatName,
            sceneName: sceneName
        ).markdownURLs
    }

    /// 计算当前知识库配置的实际聊天根目录（`<folderPath>/<subfolder>`）。
    public static func rootDirectory(folderPath: String, subfolder: String) -> URL {
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        let subfolderPath = DisplayName.subfolderPath(subfolder)
        return subfolderPath.isEmpty
            ? folder
            : folder.appendingPathComponent(subfolderPath, isDirectory: true)
    }

    /// 与 `deliver` 执行相同的导出与增量合并，同时返回本次实际新增的附件和去重后真正新增的消息批次统计。
    public static func deliverDetailed(
        urls: [URL],
        folderPath: String,
        subfolder: String,
        chatName: String?,
        sceneName: String?,
        timeZone: TimeZone = .current,
        redPacketStore: WeChatRedPacketStore? = nil
    ) throws -> DeliveryResult {
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        try FolderDelivery.validateFolder(folder)

        let root = rootDirectory(folderPath: folderPath, subfolder: subfolder)
        let billData = (redPacketStore ?? WeChatRedPacketStore()).load()
        return try write(
            urls: urls,
            root: root,
            chatName: chatName,
            sceneName: sceneName,
            timeZone: timeZone,
            billData: billData
        )
    }

    private struct ExtractedMedia {
        let linkMap: [String: String]
        let addedURLs: [URL]
    }

    private static func write(
        urls: [URL],
        root: URL,
        chatName: String?,
        sceneName: String?,
        timeZone: TimeZone,
        billData: WeChatPayBillStoreData
    ) throws -> DeliveryResult {
        guard !urls.isEmpty else { throw Failure.unreadableArchive }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        var written: [URL] = []
        var writtenSet = Set<URL>()
        var addedAttachments: [URL] = []
        var addedAttachmentPaths = Set<String>()
        var batchInsights = WeChatBatchInsights()
        var sawStructuredTranscript = false

        func recordAddedAttachments(_ urls: [URL]) {
            for url in urls {
                if addedAttachmentPaths.insert(url.standardizedFileURL.path).inserted {
                    addedAttachments.append(url)
                }
            }
        }

        for url in urls {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let isZip = url.pathExtension.lowercased() == "zip"
            let transcript = isZip ? (try? WeChatNativeArchive.transcript(data, timeZone: timeZone)) : nil

            let title = MarkdownNote.title(
                chatName: chatName,
                transcript: transcript,
                archiveName: url.lastPathComponent
            )
            let safeTitle = DisplayName.sanitize(title)
            let chatDir = root.appendingPathComponent(safeTitle, isDirectory: true)
            let attachmentsDir = chatDir.appendingPathComponent(MarkdownNote.attachmentsDirectoryName, isDirectory: true)
            try FileManager.default.createDirectory(at: chatDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)

            let preferred = chatDir.appendingPathComponent(safeTitle + ".md")

            if isZip,
               let transcript,
               let existing = try? String(contentsOf: preferred, encoding: .utf8),
               let fresh = MarkdownNote.freshRecords(
                   existingMarkdown: existing,
                   transcript: transcript,
                   timeZone: timeZone
               ) {
                sawStructuredTranscript = true
                if fresh.isEmpty {
                    // 全部消息已在笔记中：不重复写文件，但若已导入微信账单则顺手补全已有红包金额。
                    if !billData.entries.isEmpty {
                        let backfilled = RedPacketBackfill.applyToMarkdown(
                            existing,
                            billData: billData,
                            chatNameHint: chatName,
                            timeZone: timeZone
                        )
                        if backfilled.matchedCount > 0 {
                            try Data(backfilled.markdown.utf8).write(to: preferred, options: .atomic)
                        }
                    }
                    if writtenSet.insert(preferred).inserted { written.append(preferred) }
                    continue
                }

                let extracted = extractMedia(
                    from: data,
                    transcript: transcript,
                    to: attachmentsDir,
                    freshRecords: fresh
                )
                if case .merged(let merged) = MarkdownNote.merge(
                    existingMarkdown: existing,
                    transcript: transcript,
                    attachments: extracted.linkMap,
                    chatName: chatName,
                    sceneName: sceneName,
                    mergedAt: Date(),
                    timeZone: timeZone
                ) {
                    let output = billData.entries.isEmpty
                        ? merged
                        : RedPacketBackfill.applyToMarkdown(
                            merged,
                            billData: billData,
                            chatNameHint: chatName,
                            timeZone: timeZone
                        ).markdown
                    try Data(output.utf8).write(to: preferred, options: .atomic)
                    if writtenSet.insert(preferred).inserted { written.append(preferred) }
                    recordAddedAttachments(extracted.addedURLs)
                    batchInsights.merge(insights(for: fresh))
                    continue
                }
            }

            let savedStandaloneName: String
            let media: [String: String]
            if isZip {
                // 不再将原始 ZIP 复制进 archives/，只解包附件到 attachments/。
                savedStandaloneName = ""
                let extracted = extractMedia(
                    from: data,
                    transcript: transcript,
                    to: attachmentsDir,
                    freshRecords: nil
                )
                media = extracted.linkMap
                recordAddedAttachments(extracted.addedURLs)
            } else {
                guard let saved = try FolderDelivery.save(
                    [url],
                    to: attachmentsDir,
                    checkCancellation: {}
                ).first else { throw Failure.unreadableArchive }
                savedStandaloneName = saved.lastPathComponent
                media = [:]
                recordAddedAttachments([
                    attachmentsDir.appendingPathComponent(saved.lastPathComponent, isDirectory: false)
                ])
            }

            let rendered = MarkdownNote.render(
                title: title,
                chatName: chatName,
                sceneName: sceneName,
                createdAt: Date(),
                transcript: transcript,
                archiveName: savedStandaloneName,
                attachments: media,
                archiveIsStandaloneFile: !isZip,
                timeZone: timeZone
            )
            let markdown = billData.entries.isEmpty
                ? rendered
                : RedPacketBackfill.applyToMarkdown(
                    rendered,
                    billData: billData,
                    chatNameHint: chatName,
                    timeZone: timeZone
                ).markdown
            let note = uniqueURL(
                in: chatDir,
                name: safeTitle + ".md"
            )
            try Data(markdown.utf8).write(to: note, options: .atomic)
            if writtenSet.insert(note).inserted { written.append(note) }
            if let transcript {
                if let records = transcript.records {
                    sawStructuredTranscript = true
                    batchInsights.merge(insights(for: records))
                } else {
                    batchInsights.merge(WeChatBatchInsights(start: transcript.start, end: transcript.end))
                }
            }
        }

        if sawStructuredTranscript, batchInsights.messageCount == nil {
            batchInsights.messageCount = 0
        }

        return DeliveryResult(
            markdownURLs: written,
            addedAttachments: addedAttachments,
            batchInsights: batchInsights
        )
    }

    private static func insights(for records: [WeChatTranscriptRecord]) -> WeChatBatchInsights {
        guard !records.isEmpty else { return WeChatBatchInsights(messageCount: 0) }
        return WeChatBatchInsights(
            senders: Set(records.map(\.sender).map(GroupName.normalizeSender).filter { !$0.isEmpty }),
            start: records.map(\.date).min(),
            end: records.map(\.date).max(),
            messageCount: records.count
        )
    }

    private static func extractMedia(
        from data: Data,
        transcript: WeChatNativeArchive.Transcript?,
        to attachments: URL,
        freshRecords: [WeChatTranscriptRecord]?
    ) -> ExtractedMedia {
        guard transcript != nil else { return ExtractedMedia(linkMap: [:], addedURLs: []) }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("wechatbridge-media-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let names = try WeChatNativeArchive.extract(data, to: staging)
                .filter { $0 != transcript?.path }
            guard !names.isEmpty else { return ExtractedMedia(linkMap: [:], addedURLs: []) }
            let sources = names.map { staging.appendingPathComponent($0) }

            var linkMap: [String: String] = [:]
            var toSave: [URL] = []

            if let freshRecords {
                for source in sources {
                    let existingName = sanitizedAttachmentName(source.lastPathComponent)
                    let existingURL = attachments.appendingPathComponent(existingName, isDirectory: false)
                    if filesHaveSameContents(source, existingURL) {
                        // 已存在内容完全一致的同名附件：不重复存副本；只有新消息明确引用时才保留链接映射。
                        if freshRecords.contains(where: { $0.text.contains(source.lastPathComponent) }) {
                            linkMap[source.lastPathComponent] = existingName
                        }
                        continue
                    }
                    toSave.append(source)
                }
            } else {
                toSave = sources
            }

            guard !toSave.isEmpty else {
                return ExtractedMedia(linkMap: linkMap, addedURLs: [])
            }
            let saved = try FolderDelivery.save(toSave, to: attachments, checkCancellation: {})
            var addedURLs: [URL] = []
            for (source, destination) in zip(toSave, saved) {
                let savedName = destination.lastPathComponent
                linkMap[source.lastPathComponent] = savedName
                // 保持与传入 attachments 相同的路径前缀，避免 /var 与 /private/var 前缀不一致。
                addedURLs.append(attachments.appendingPathComponent(savedName, isDirectory: false))
            }
            return ExtractedMedia(linkMap: linkMap, addedURLs: addedURLs)
        } catch {
            return ExtractedMedia(linkMap: [:], addedURLs: [])
        }
    }

    private static func sanitizedAttachmentName(_ rawName: String) -> String {
        var name = DisplayName.sanitize(rawName)
        while name.utf8.count > 200 { name.removeLast() }
        return name
    }

    private static func filesHaveSameContents(_ lhs: URL, _ rhs: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: rhs.path),
              let lhsValues = try? lhs.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              let rhsValues = try? rhs.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              lhsValues.isRegularFile == true,
              rhsValues.isRegularFile == true,
              lhsValues.fileSize == rhsValues.fileSize,
              let lhsData = try? Data(contentsOf: lhs, options: .mappedIfSafe),
              let rhsData = try? Data(contentsOf: rhs, options: .mappedIfSafe)
        else { return false }
        return lhsData == rhsData
    }

    private static func uniqueURL(in folder: URL, name: String) -> URL {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " \(number)"
            let candidate = folder.appendingPathComponent("\(stem)\(suffix).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }
}
