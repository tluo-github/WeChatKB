import Foundation

/// Writes WeChat archives into a local Markdown knowledge base, archived in a
/// dedicated folder per chat:
///
/// ```
/// <folderPath>/<subfolder>/<chatName>/
/// ├── <chatName>.md
/// ├── attachments/     # unpacked images, videos, PDFs, documents
/// └── archives/        # durable copy of the original WeChat ZIP
/// ```
///
/// Standard CommonMark links (`![img](attachments/...)`, `[doc](attachments/...)`)
/// ensure both humans and terminal CLI agents (Codex, Claude Code, agy) can read
/// the conversation and inspect its attachments directly without unzipping.
public enum KnowledgeDelivery {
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
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        try FolderDelivery.validateFolder(folder)

        let subfolderPath = DisplayName.subfolderPath(subfolder)
        let root = subfolderPath.isEmpty
            ? folder
            : folder.appendingPathComponent(subfolderPath, isDirectory: true)
        return try write(
            urls: urls,
            root: root,
            chatName: chatName,
            sceneName: sceneName
        )
    }

    @discardableResult
    private static func write(
        urls: [URL],
        root: URL,
        chatName: String?,
        sceneName: String?
    ) throws -> [URL] {
        guard !urls.isEmpty else { throw Failure.unreadableArchive }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        var written: [URL] = []
        var writtenSet = Set<URL>()
        for url in urls {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let isZip = url.pathExtension.lowercased() == "zip"
            let transcript = isZip ? (try? WeChatNativeArchive.transcript(data)) : nil

            let title = MarkdownNote.title(
                chatName: chatName,
                transcript: transcript,
                archiveName: url.lastPathComponent
            )
            let safeTitle = DisplayName.sanitize(title)
            let chatDir = root.appendingPathComponent(safeTitle, isDirectory: true)
            let attachmentsDir = chatDir.appendingPathComponent(MarkdownNote.attachmentsDirectoryName, isDirectory: true)
            let archivesDir = chatDir.appendingPathComponent(MarkdownNote.archivesDirectoryName, isDirectory: true)
            try FileManager.default.createDirectory(at: chatDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)

            let savedPrimary: URL
            let media: [String: String]
            if isZip {
                try FileManager.default.createDirectory(at: archivesDir, withIntermediateDirectories: true)
                guard let archive = try FolderDelivery.save(
                    [url],
                    to: archivesDir,
                    checkCancellation: {}
                ).first else { throw Failure.unreadableArchive }
                savedPrimary = archive
                media = extractMedia(
                    from: data,
                    transcript: transcript,
                    to: attachmentsDir
                )
            } else {
                guard let saved = try FolderDelivery.save(
                    [url],
                    to: attachmentsDir,
                    checkCancellation: {}
                ).first else { throw Failure.unreadableArchive }
                savedPrimary = saved
                media = [:]
            }

            let markdown = MarkdownNote.render(
                title: title,
                chatName: chatName,
                sceneName: sceneName,
                createdAt: Date(),
                transcript: transcript,
                archiveName: savedPrimary.lastPathComponent,
                attachments: media,
                archiveIsStandaloneFile: !isZip
            )
            let preferred = chatDir.appendingPathComponent(safeTitle + ".md")
            if let transcript,
               let existing = try? String(contentsOf: preferred, encoding: .utf8) {
                switch MarkdownNote.merge(
                    existingMarkdown: existing,
                    transcript: transcript,
                    attachments: media,
                    archiveName: savedPrimary.lastPathComponent,
                    chatName: chatName,
                    sceneName: sceneName,
                    mergedAt: Date()
                ) {
                case .merged(let merged):
                    try Data(merged.utf8).write(to: preferred, options: .atomic)
                    if writtenSet.insert(preferred).inserted { written.append(preferred) }
                    continue
                case .nothingNew:
                    if writtenSet.insert(preferred).inserted { written.append(preferred) }
                    continue
                case .notApplicable:
                    break
                }
            }
            let note = uniqueURL(
                in: chatDir,
                name: safeTitle + ".md"
            )
            try Data(markdown.utf8).write(to: note, options: .atomic)
            if writtenSet.insert(note).inserted { written.append(note) }
        }
        return written
    }

    private static func extractMedia(
        from data: Data,
        transcript: WeChatNativeArchive.Transcript?,
        to attachments: URL
    ) -> [String: String] {
        guard transcript != nil else { return [:] }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("wechatbridge-media-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let names = try WeChatNativeArchive.extract(data, to: staging)
                .filter { $0 != transcript?.path }
            guard !names.isEmpty else { return [:] }
            let sources = names.map { staging.appendingPathComponent($0) }
            let saved = try FolderDelivery.save(sources, to: attachments, checkCancellation: {})
            var result: [String: String] = [:]
            for (source, destination) in zip(sources, saved) {
                result[source.lastPathComponent] = destination.lastPathComponent
            }
            return result
        } catch {
            return [:]
        }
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
