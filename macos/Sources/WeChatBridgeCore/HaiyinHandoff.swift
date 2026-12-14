import Foundation

/// 「到海印处理」前的准备：先照常存进 Markdown 知识库（`<知识库>/<子文件夹>/<聊天名>/`，含 `attachments/`，
/// 不再保留原始 ZIP），再把 `<聊天名>.md` 和**这次新增的附件**的长期路径交给海印；海印不再复制，直接在 md 所在文件夹开 AI。
///
/// `meta.json` 写在临时目录，命令返回后删除（海印在返回前读完，`pending` 也一样）；
/// 其中的 `timeRange` / `messageCount` / `senders` 描述的是**这次新增的那批**消息。
/// 这里只记路径和数量，不读、不回显聊天正文。
public struct HaiyinHandoff: Equatable, Sendable {
    public let chat: String
    public let markdownURLs: [URL]
    public let files: [URL]
    public let metaURL: URL
    public let meta: HaiyinInboxMeta

    public static func prepare(
        urls: [URL],
        groupName: String?,
        folderPath: String,
        subfolder: String,
        staging: URL,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> HaiyinHandoff {
        let rawInsights = (try? WeChatBatchInsightsReader.read(urls: urls, timeZone: timeZone)) ?? WeChatBatchInsights()
        let exportName = exportChatName(
            groupName: groupName,
            senders: rawInsights.senders,
            now: now,
            timeZone: timeZone
        )

        let delivered = try KnowledgeDelivery.deliverDetailed(
            urls: urls,
            folderPath: folderPath,
            subfolder: subfolder,
            chatName: exportName,
            sceneName: nil,
            timeZone: timeZone
        )
        let markdownURLs = delivered.markdownURLs.filter { $0.pathExtension.lowercased() == "md" }
        guard !markdownURLs.isEmpty else { throw KnowledgeDelivery.Failure.unreadableArchive }

        let chat = DeskCLIBridge.chatName(groupName: exportName, markdownURLs: markdownURLs)
        let batch = delivered.batchInsights
        let meta = HaiyinInboxMeta(
            chat: chat,
            start: batch.start,
            end: batch.end,
            senders: Array(batch.senders),
            messageCount: batch.messageCount,
            timeZone: timeZone
        )
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let metaURL = staging.appendingPathComponent("meta.json", isDirectory: false)
        try meta.encoded().write(to: metaURL, options: .atomic)

        return HaiyinHandoff(
            chat: chat,
            markdownURLs: markdownURLs,
            files: DeskCLIBridge.inboxFiles(
                markdownURLs: markdownURLs,
                addedAttachments: delivered.addedAttachments
            ),
            metaURL: metaURL,
            meta: meta
        )
    }

    /// 存进知识库用的聊天名：读到群名就用；读不到但聊天记录里有发送人，交给 `MarkdownNote.title`
    /// 起「甲与乙的聊天」这类名字；连发送人都没有，用「微信聊天-<年月日-时分>」，
    /// 绝不拿消息正文或「Zip归档」这种压缩包名当聊天名。
    public static func exportChatName(
        groupName: String?,
        senders: Set<String>,
        now: Date,
        timeZone: TimeZone = .current
    ) -> String? {
        if let name = groupName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if !senders.isEmpty { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return L10n.format("微信聊天-%@", formatter.string(from: now))
    }
}
