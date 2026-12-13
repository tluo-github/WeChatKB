@testable import WeChatBridgeApp
import Foundation
import WeChatBridgeCore
import XCTest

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
            ["项目群.md", "attachments/photo.png", "archives/聊天记录.zip"]
        )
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
            ["archives", "attachments", "项目群.md"]
        )

        let markdown = try String(contentsOf: note, encoding: .utf8)
        XCTAssertTrue(markdown.contains("# 项目群"))
        XCTAssertTrue(markdown.contains("甲"))
        XCTAssertTrue(markdown.contains("[聊天记录.zip](archives/聊天记录.zip)"))
        XCTAssertTrue(markdown.contains("![photo.png](attachments/photo.png)"))
        XCTAssertFalse(markdown.contains("[["))

        let attachments = try fm.contentsOfDirectory(atPath: chatDir.appendingPathComponent("attachments").path).sorted()
        XCTAssertEqual(attachments, ["photo.png"])
        let archives = try fm.contentsOfDirectory(atPath: chatDir.appendingPathComponent("archives").path).sorted()
        XCTAssertEqual(archives, ["聊天记录.zip"])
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
        XCTAssertTrue(fm.fileExists(atPath: destination.appendingPathComponent("WeChatKB/2026/项目群/archives/聊天记录.zip").path))
        XCTAssertTrue(fm.fileExists(atPath: destination.appendingPathComponent("WeChatKB/2026/项目群/attachments/photo.png").path))
    }
}
