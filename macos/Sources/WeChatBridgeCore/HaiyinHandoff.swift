import Foundation

/// 「到海印处理」前的准备：在临时目录里把这一批单独导出成 Markdown + `attachments/`
/// （只含这次转发的消息和附件，不带知识库里同名聊天的历史），再写好 `--meta` 用的 `meta.json`。
///
/// 海印收件会把文件复制进自己的 `~/Documents/海印/inbox/`，命令返回后临时目录即可删除。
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
        staging: URL,
        timeZone: TimeZone = .current
    ) throws -> HaiyinHandoff {
        let exportRoot = staging.appendingPathComponent("export", isDirectory: true)
        try FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)

        let notes = try KnowledgeDelivery.deliver(
            urls: urls,
            folderPath: exportRoot.path,
            subfolder: "",
            chatName: groupName,
            sceneName: nil
        )
        let markdownURLs = notes.filter { $0.pathExtension.lowercased() == "md" }
        guard !markdownURLs.isEmpty else { throw KnowledgeDelivery.Failure.unreadableArchive }

        let chat = DeskCLIBridge.chatName(groupName: groupName, markdownURLs: markdownURLs)
        let insights = (try? WeChatBatchInsightsReader.read(urls: urls)) ?? WeChatBatchInsights()
        let meta = HaiyinInboxMeta(
            chat: chat,
            start: insights.start,
            end: insights.end,
            senders: Array(insights.senders),
            messageCount: insights.messageCount,
            timeZone: timeZone
        )
        let metaURL = staging.appendingPathComponent("meta.json", isDirectory: false)
        try meta.encoded().write(to: metaURL, options: .atomic)

        return HaiyinHandoff(
            chat: chat,
            markdownURLs: markdownURLs,
            files: DeskCLIBridge.inboxFiles(markdownURLs: markdownURLs),
            metaURL: metaURL,
            meta: meta
        )
    }
}
