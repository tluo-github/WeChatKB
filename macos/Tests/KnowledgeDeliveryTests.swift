@testable import WeChatBridgeApp
import Foundation
import WeChatBridgeCore
import XCTest
import zlib

final class KnowledgeDeliveryTests: XCTestCase {
    private let storedZIP = "UEsDBBQAAAgAAMBAJV0fGRySiQAAAIkAAAAQAAAA6IGK5aSp6K6w5b2VLnR4dMK355SyCjIwMjblubQ55pyINeaXpSAwODowNQrkvaDlpb0K56ys5LqM6KGMCgrCt+S5mQoyMDI25bm0OeaciDXml6UgMDg6MDUK5L2g5aW9CuesrOS6jOihjAoKwrfnlLIKMjAyNuW5tDnmnIg15pelIDA4OjA2CmltYWdlcy9waG90by5wbmcKUEsDBBQAAAAAAMBAJV2KfiaRIAAAACAAAAAQAAAAaW1hZ2VzL3Bob3RvLnBuZwABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fUEsBAhQDFAAACAAAwEAlXR8ZHJKJAAAAiQAAABAAAAAAAAAAAAAAAIABAAAAAOiBiuWkqeiusOW9lS50eHRQSwECFAMUAAAAAADAQCVdin4mkSAAAAAgAAAAEAAAAAAAAAAAAAAAgAG3AAAAaW1hZ2VzL3Bob3RvLnBuZ1BLBQYAAAAAAgACAHwAAAAFAQAAAAA="

    private var root: URL!
    private var destination: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("wechatbridge-knowledge-tests-" + UUID().uuidString, isDirectory: true)
        destination = root.appendingPathComponent("Notes", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func source() throws -> URL {
        let url = root.appendingPathComponent("聊天记录.zip")
        try XCTUnwrap(Data(base64Encoded: storedZIP)).write(to: url)
        return url
    }

    func testHaiyinHandoffUsesLongTermKnowledgeBasePathsAndWritesMeta() throws {
        let staging = root.appendingPathComponent("haiyin-staging", isDirectory: true)
        let handoff = try HaiyinHandoff.prepare(
            urls: [try source()],
            groupName: "项目群",
            folderPath: destination.path,
            subfolder: "",
            staging: staging,
            timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        )

        // 交给海印的就是知识库里的长期文件，不在临时目录。
        let chatDir = destination.appendingPathComponent("项目群", isDirectory: true)
        XCTAssertEqual(handoff.chat, "项目群")
        XCTAssertEqual(handoff.markdownURLs, [chatDir.appendingPathComponent("项目群.md")])
        XCTAssertEqual(
            handoff.files.map { $0.path.replacingOccurrences(of: chatDir.path + "/", with: "") },
            ["项目群.md", "attachments/photo.png"]
        )
        XCTAssertFalse(fm.fileExists(atPath: chatDir.appendingPathComponent("archives").path))
        XCTAssertTrue(handoff.files.allSatisfy { fm.fileExists(atPath: $0.path) })

        XCTAssertEqual(handoff.metaURL, staging.appendingPathComponent("meta.json"))
        let meta = try JSONDecoder().decode(HaiyinInboxMeta.self, from: Data(contentsOf: handoff.metaURL))
        XCTAssertEqual(meta, handoff.meta)
        XCTAssertEqual(meta.chat, "项目群")
        XCTAssertEqual(meta.messageCount, 3)
        XCTAssertEqual(meta.senders, ["乙", "甲"].sorted())
        XCTAssertEqual(meta.timeRange?.start, "2026-09-05T08:05:00+08:00")
        XCTAssertEqual(meta.timeRange?.end, "2026-09-05T08:06:00+08:00")
        // meta.json 不写进知识库。
        XCTAssertFalse(fm.fileExists(atPath: chatDir.appendingPathComponent("meta.json").path))
    }

    func testHaiyinHandoffWithoutGroupNameNamesTheChatBySenders() throws {
        let handoff = try HaiyinHandoff.prepare(
            urls: [try source()],
            groupName: nil,
            folderPath: destination.path,
            subfolder: "",
            staging: root.appendingPathComponent("haiyin-untitled", isDirectory: true)
        )
        XCTAssertTrue(handoff.chat.hasSuffix("的聊天"), handoff.chat)
        XCTAssertEqual(handoff.chat, handoff.markdownURLs.first?.deletingPathExtension().lastPathComponent)
    }

    func testHaiyinExportChatNameNeverFallsBackToArchiveName() throws {
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = Date(timeIntervalSince1970: 1_797_157_800) // 2026-12-13 18:30 +08:00
        XCTAssertEqual(HaiyinHandoff.exportChatName(groupName: " 西瓜虫 ", senders: [], now: now, timeZone: shanghai), "西瓜虫")
        XCTAssertNil(HaiyinHandoff.exportChatName(groupName: nil, senders: ["甲"], now: now, timeZone: shanghai))
        XCTAssertEqual(
            HaiyinHandoff.exportChatName(groupName: "  ", senders: [], now: now, timeZone: shanghai),
            "微信聊天-20261213-1830"
        )
    }

    func testFolderDeliveryArchivesByChatNameWithStandardMarkdownAndAttachments() throws {
        let notes = try KnowledgeDelivery.deliver(
            urls: [try source()],
            folderPath: destination.path,
            subfolder: "",
            chatName: "项目群",
            sceneName: nil
        )
        let chatDir = destination.appendingPathComponent("项目群", isDirectory: true)
        let note = chatDir.appendingPathComponent("项目群.md")
        XCTAssertEqual(notes, [note])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), ["项目群"])
        XCTAssertEqual(
            try fm.contentsOfDirectory(atPath: chatDir.path).sorted(),
            ["attachments", "项目群.md"]
        )

        let markdown = try String(contentsOf: note, encoding: .utf8)
        XCTAssertTrue(markdown.contains("# 项目群"))
        XCTAssertTrue(markdown.contains("甲"))
        XCTAssertFalse(markdown.contains("archives/"))
        XCTAssertTrue(markdown.contains("![photo.png](attachments/photo.png)"))
        XCTAssertFalse(markdown.contains("[["))

        let attachments = try fm.contentsOfDirectory(atPath: chatDir.appendingPathComponent("attachments").path).sorted()
        XCTAssertEqual(attachments, ["photo.png"])
        XCTAssertFalse(fm.fileExists(atPath: chatDir.appendingPathComponent("archives").path))
    }

    func testFolderDeliveryRejectsAMissingDestinationFolder() throws {
        let archive = try source()
        let missing = root.appendingPathComponent("gone", isDirectory: true)
        XCTAssertThrowsError(
            try KnowledgeDelivery.deliver(urls: [archive], folderPath: missing.path, subfolder: "", chatName: nil, sceneName: nil)
        )
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), [])
    }

    func testFolderDeliveryNumbersANoteItDidNotWrite() throws {
        let chatDir = destination.appendingPathComponent("项目群", isDirectory: true)
        let existing = chatDir.appendingPathComponent("项目群.md")
        try fm.createDirectory(at: chatDir, withIntermediateDirectories: true)
        try Data("user's own note".utf8).write(to: existing)
        let notes = try KnowledgeDelivery.deliver(
            urls: [try source()],
            folderPath: destination.path,
            subfolder: "",
            chatName: "项目群",
            sceneName: nil
        )
        XCTAssertEqual(notes, [chatDir.appendingPathComponent("项目群 2.md")])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "user's own note")
    }

    func testFolderDeliveryHonoursACustomSubfolder() throws {
        let notes = try KnowledgeDelivery.deliver(
            urls: [try source()],
            folderPath: destination.path,
            subfolder: "WeChatKB/2026",
            chatName: "项目群",
            sceneName: nil
        )
        XCTAssertEqual(notes, [destination.appendingPathComponent("WeChatKB/2026/项目群/项目群.md")])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path), ["WeChatKB"])
        XCTAssertFalse(fm.fileExists(atPath: destination.appendingPathComponent("WeChatKB/2026/项目群/archives").path))
        XCTAssertTrue(fm.fileExists(atPath: destination.appendingPathComponent("WeChatKB/2026/项目群/attachments/photo.png").path))
    }

    func testHaiyinHandoffIncrementalOnlySendsNewAttachmentsAndNewBatchMeta() throws {
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let firstZip = root.appendingPathComponent("第一批.zip")
        let photo1 = Data([0x01, 0x02, 0x03, 0x04])
        try makeStoredZIP(entries: [
            ("聊天记录.txt", Data("""
            ·甲
            2026年9月5日 08:05
            早安

            ·乙
            2026年9月5日 08:06
            看图 images/photo1.png
            """.utf8)),
            ("images/photo1.png", photo1),
        ]).write(to: firstZip)

        let first = try HaiyinHandoff.prepare(
            urls: [firstZip],
            groupName: "项目群",
            folderPath: destination.path,
            subfolder: "",
            staging: root.appendingPathComponent("staging-1", isDirectory: true),
            timeZone: shanghai
        )
        let chatDir = destination.appendingPathComponent("项目群", isDirectory: true)
        XCTAssertEqual(
            first.files.map { $0.path.replacingOccurrences(of: chatDir.path + "/", with: "") },
            ["项目群.md", "attachments/photo1.png"]
        )
        XCTAssertEqual(first.meta.messageCount, 2)
        XCTAssertEqual(first.meta.timeRange?.start, "2026-09-05T08:05:00+08:00")
        XCTAssertEqual(first.meta.timeRange?.end, "2026-09-05T08:06:00+08:00")

        // 模拟老聊天目录里原本遗留的 archives/ 文件夹：不能被代码删除，也绝不能传给海印。
        let legacyArchives = chatDir.appendingPathComponent("archives", isDirectory: true)
        try fm.createDirectory(at: legacyArchives, withIntermediateDirectories: true)
        let legacyZip = legacyArchives.appendingPathComponent("legacy.zip")
        try Data("old-zip".utf8).write(to: legacyZip)

        // 第二批：包含 1 条重叠旧消息（含旧图 photo1.png）+ 2 条新消息（含新图 photo2.png）。
        let secondZip = root.appendingPathComponent("第二批.zip")
        let photo2 = Data([0x0A, 0x0B, 0x0C, 0x0D, 0x0E])
        try makeStoredZIP(entries: [
            ("聊天记录.txt", Data("""
            ·乙
            2026年9月5日 08:06
            看图 images/photo1.png

            ·丙
            2026年9月5日 09:10
            补充方案

            ·丁
            2026年9月5日 09:15
            附图 images/photo2.png
            """.utf8)),
            ("images/photo1.png", photo1),
            ("images/photo2.png", photo2),
        ]).write(to: secondZip)

        let second = try HaiyinHandoff.prepare(
            urls: [secondZip],
            groupName: "项目群",
            folderPath: destination.path,
            subfolder: "",
            staging: root.appendingPathComponent("staging-2", isDirectory: true),
            timeZone: shanghai
        )

        // 遗留 archives/ 不删，也不再写入新 zip。
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: legacyArchives.path), ["legacy.zip"])
        // attachments/ 里没有为重叠旧图生成 photo1 (2).png。
        XCTAssertEqual(
            try fm.contentsOfDirectory(atPath: chatDir.appendingPathComponent("attachments").path).sorted(),
            ["photo1.png", "photo2.png"]
        )
        // 交给海印的只有 md 和本次新增的 photo2.png，不含 photo1.png 和 legacy.zip。
        XCTAssertEqual(
            second.files.map { $0.path.replacingOccurrences(of: chatDir.path + "/", with: "") },
            ["项目群.md", "attachments/photo2.png"]
        )
        // --meta 描述的是这次真正新增的 2 条消息（09:10~09:15），不是整个聊天也不是含重叠的 3 条。
        XCTAssertEqual(second.meta.messageCount, 2)
        XCTAssertEqual(second.meta.senders, ["丙", "丁"].sorted())
        XCTAssertEqual(second.meta.timeRange?.start, "2026-09-05T09:10:00+08:00")
        XCTAssertEqual(second.meta.timeRange?.end, "2026-09-05T09:15:00+08:00")

        // 合并后的 md 总消息数是 4，且无 archives/ 链接。
        let markdown = try String(contentsOf: chatDir.appendingPathComponent("项目群.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("messages: 4"))
        XCTAssertFalse(markdown.contains("archives/"))
    }

    func testHaiyinHandoffDuplicateBatchReportsZeroNewMessagesAndNoAddedAttachments() throws {
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let zip = try source()
        _ = try HaiyinHandoff.prepare(
            urls: [zip],
            groupName: "项目群",
            folderPath: destination.path,
            subfolder: "",
            staging: root.appendingPathComponent("staging-first", isDirectory: true),
            timeZone: shanghai
        )
        let repeated = try HaiyinHandoff.prepare(
            urls: [zip],
            groupName: "项目群",
            folderPath: destination.path,
            subfolder: "",
            staging: root.appendingPathComponent("staging-repeat", isDirectory: true),
            timeZone: shanghai
        )
        let chatDir = destination.appendingPathComponent("项目群", isDirectory: true)
        XCTAssertEqual(
            repeated.files.map { $0.path.replacingOccurrences(of: chatDir.path + "/", with: "") },
            ["项目群.md"]
        )
        XCTAssertEqual(
            try fm.contentsOfDirectory(atPath: chatDir.appendingPathComponent("attachments").path),
            ["photo.png"]
        )
        XCTAssertEqual(repeated.meta.messageCount, 0)
        XCTAssertNil(repeated.meta.timeRange)
        XCTAssertNil(repeated.meta.senders)
    }

    func testRenamedOrMergedExportAppendsIntoExistingTargetFolderWithoutSplitting() throws {
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let firstZip = root.appendingPathComponent("西瓜虫-第一批.zip")
        let img1 = Data([0x11, 0x22, 0x33])
        try makeStoredZIP(entries: [
            ("聊天记录.txt", Data("""
            ·西瓜虫
            2026年12月13日 10:00
            第一批消息 images/a.png
            """.utf8)),
            ("images/a.png", img1),
        ]).write(to: firstZip)

        // 第一次导出：正常识别为「西瓜虫」
        _ = try KnowledgeDelivery.deliver(
            urls: [firstZip],
            folderPath: destination.path,
            subfolder: "微信流",
            chatName: "西瓜虫",
            sceneName: nil
        )

        // 第二次导出：假设自动识别异常，用户在确认框选择归并进「西瓜虫」（并记录别名）
        let secondZip = root.appendingPathComponent("西瓜虫-第二批.zip")
        let img2 = Data([0x44, 0x55, 0x66, 0x77])
        try makeStoredZIP(entries: [
            ("聊天记录.txt", Data("""
            ·西瓜虫
            2026年12月13日 10:00
            第一批消息 images/a.png

            ·站长
            2026年12月13日 10:05
            第二批追问 images/b.png
            """.utf8)),
            ("images/a.png", img1),
            ("images/b.png", img2),
        ]).write(to: secondZip)

        var aliases = ChatNameAliases()
        aliases.record(detected: "临时错名", confirmed: "西瓜虫")
        let existingFolders = KnowledgeBaseFolders.list(folderPath: destination.path, subfolder: "微信流")
        let suggestion = ChatNameResolver.suggest(
            detectedChatName: "临时错名",
            transcript: ChatNameResolver.firstTranscript(in: [secondZip], timeZone: shanghai),
            existingFolders: existingFolders,
            aliases: aliases,
            timeZone: shanghai
        )
        XCTAssertEqual(suggestion.suggestedName, "西瓜虫")
        XCTAssertTrue(suggestion.matchedExistingFolder)

        let delivered = try KnowledgeDelivery.deliverDetailed(
            urls: [secondZip],
            folderPath: destination.path,
            subfolder: "微信流",
            chatName: suggestion.suggestedName,
            sceneName: nil,
            timeZone: shanghai
        )

        let kbRoot = destination.appendingPathComponent("微信流", isDirectory: true)
        // 知识库根目录下永远只有「西瓜虫」一个文件夹，绝不分裂出第二个目录。
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: kbRoot.path), ["西瓜虫"])
        let chatDir = kbRoot.appendingPathComponent("西瓜虫", isDirectory: true)
        let noteURL = chatDir.appendingPathComponent("西瓜虫.md")
        XCTAssertEqual(delivered.markdownURLs, [noteURL])
        XCTAssertEqual(
            try fm.contentsOfDirectory(atPath: chatDir.appendingPathComponent("attachments").path).sorted(),
            ["a.png", "b.png"]
        )
        XCTAssertEqual(delivered.batchInsights.messageCount, 1)

        let mergedMarkdown = try String(contentsOf: noteURL, encoding: .utf8)
        XCTAssertTrue(mergedMarkdown.contains("messages: 2"))
        XCTAssertTrue(mergedMarkdown.contains("第一批消息"))
        XCTAssertTrue(mergedMarkdown.contains("第二批追问"))
        XCTAssertTrue(mergedMarkdown.contains("![a.png](attachments/a.png)"))
        XCTAssertTrue(mergedMarkdown.contains("![b.png](attachments/b.png)"))
    }

    private func makeStoredZIP(entries: [(String, Data)]) -> Data {
        func appendLE16(_ data: inout Data, _ value: UInt16) {
            var le = value.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }
        func appendLE32(_ data: inout Data, _ value: UInt32) {
            var le = value.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        var archive = Data()
        var central = Data()
        for (name, body) in entries {
            let nameData = Data(name.utf8)
            let crc: UInt32 = body.withUnsafeBytes { ptr in
                guard let base = ptr.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                return UInt32(crc32(0, base, uInt(body.count)))
            }
            let offset = UInt32(archive.count)
            appendLE32(&archive, 0x04034b50)
            appendLE16(&archive, 20)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE32(&archive, crc)
            appendLE32(&archive, UInt32(body.count))
            appendLE32(&archive, UInt32(body.count))
            appendLE16(&archive, UInt16(nameData.count))
            appendLE16(&archive, 0)
            archive.append(nameData)
            archive.append(body)

            appendLE32(&central, 0x02014b50)
            appendLE16(&central, 20)
            appendLE16(&central, 20)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE32(&central, crc)
            appendLE32(&central, UInt32(body.count))
            appendLE32(&central, UInt32(body.count))
            appendLE16(&central, UInt16(nameData.count))
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE32(&central, 0)
            appendLE32(&central, offset)
            central.append(nameData)
        }
        let centralOffset = UInt32(archive.count)
        archive.append(central)
        appendLE32(&archive, 0x06054b50)
        appendLE16(&archive, 0)
        appendLE16(&archive, 0)
        appendLE16(&archive, UInt16(entries.count))
        appendLE16(&archive, UInt16(entries.count))
        appendLE32(&archive, UInt32(central.count))
        appendLE32(&archive, centralOffset)
        appendLE16(&archive, 0)
        return archive
    }
}
