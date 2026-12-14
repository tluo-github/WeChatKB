import Foundation
import XCTest
@testable import WeChatBridgeCore

final class ObsidianNoteTests: XCTestCase {
    func testRendersFrontmatterAndStandardMarkdownLinks() throws {
        let body = """
        ·甲
        2026年9月20日 09:10
        第一条

        ·乙
        2026年9月20日 09:11
        第二条
        """
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: body,
            records: try WeChatTranscriptRecord.parse(body, timeZone: TimeZone(secondsFromGMT: 0)!)
        )
        XCTAssertEqual(
            MarkdownNote.title(
                chatName: "项目群 (8)",
                transcript: transcript,
                archiveName: "Zip归档.zip"
            ),
            "项目群 (8)"
        )
        let note = MarkdownNote.render(
            title: "项目群 (8)",
            chatName: "项目群 (8)",
            sceneName: "项目周会",
            createdAt: Date(timeIntervalSince1970: 0),
            transcript: transcript,
            archiveName: "项目群.zip",
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertTrue(note.contains("title: \"项目群 (8)\""))
        XCTAssertTrue(note.contains("chat: \"项目群 (8)\""))
        XCTAssertTrue(note.contains("scene: \"项目周会\""))
        XCTAssertFalse(note.contains("archives/"))
        XCTAssertTrue(note.contains("> 来源：微信"))
        XCTAssertFalse(note.contains("[["))
        XCTAssertTrue(note.contains("**甲**"))
        XCTAssertTrue(note.contains("第一条"))
    }

    func testEmbedsImageAttachmentWithStandardMarkdownSyntax() throws {
        let body = """
        ·甲
        2026年9月20日 09:10
        [图片] 微信图片_202609202355_1.jpg
        """
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: body,
            records: try WeChatTranscriptRecord.parse(body, timeZone: TimeZone(secondsFromGMT: 0)!)
        )
        let note = MarkdownNote.render(
            title: "项目群",
            chatName: "项目群",
            sceneName: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            transcript: transcript,
            archiveName: "项目群.zip",
            attachments: ["微信图片_202609202355_1.jpg": "微信图片_202609202355_1.jpg"],
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertTrue(note.contains("""
        [图片] 微信图片_202609202355_1.jpg

        ![微信图片_202609202355_1.jpg](attachments/微信图片_202609202355_1.jpg)
        """))
    }

    func testLongerAttachmentNameWinsAndUnreferencedAttachmentsAreListed() throws {
        let body = """
        ·甲
        2026年9月20日 09:10
        [图片] 微信图片_202609202355_11.jpg
        """
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: body,
            records: try WeChatTranscriptRecord.parse(body, timeZone: TimeZone(secondsFromGMT: 0)!)
        )
        let note = MarkdownNote.render(
            title: "项目群",
            chatName: "项目群",
            sceneName: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            transcript: transcript,
            archiveName: "项目群.zip",
            attachments: [
                "微信图片_202609202355_1.jpg": "微信图片_202609202355_1.jpg",
                "微信图片_202609202355_11.jpg": "微信图片_202609202355_11.jpg",
            ],
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertTrue(note.contains("""
        [图片] 微信图片_202609202355_11.jpg

        ![微信图片_202609202355_11.jpg](attachments/微信图片_202609202355_11.jpg)
        """))
        XCTAssertTrue(note.contains("## 其他附件"))
        XCTAssertTrue(note.contains("![微信图片_202609202355_1.jpg](attachments/微信图片_202609202355_1.jpg)"))
    }

    func testOCRTitleWinsOverTranscriptParticipants() {
        let body = """
        ·甲
        2026年9月20日 09:10
        第一条
        """
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: body,
            records: try! WeChatTranscriptRecord.parse(body, timeZone: TimeZone(secondsFromGMT: 0)!)
        )
        XCTAssertEqual(
            MarkdownNote.title(
                chatName: "AI先行者联盟",
                transcript: transcript,
                archiveName: "微信聊天记录.zip"
            ),
            "AI先行者联盟"
        )
    }

    func testQuotesYamlSpecialCharacters() {
        XCTAssertEqual(
            MarkdownNote.title(chatName: nil, transcript: nil, archiveName: "Zip归档.zip"),
            "Zip归档"
        )
        let note = MarkdownNote.render(
            title: "a \"quoted\" title",
            chatName: nil,
            sceneName: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            transcript: nil,
            archiveName: "chat.zip"
        )
        XCTAssertTrue(note.contains("title: \"a \\\"quoted\\\" title\""))
        XCTAssertTrue(note.contains("未能从原始归档中解析聊天文本"))
    }

    func testMergeKeepsOneNoteAndAppendsOnlyNewMessages() throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        func transcript(_ body: String) throws -> WeChatNativeArchive.Transcript {
            WeChatNativeArchive.Transcript(
                path: "聊天记录.txt",
                body: body,
                records: try WeChatTranscriptRecord.parse(body, timeZone: zone)
            )
        }
        let first = try transcript("·甲\n2026年9月20日 09:10\n在吗\n")
        let second = try transcript("·甲\n2026年9月20日 09:10\n在吗\n\n·甲\n2026年9月20日 09:10\n看到了吗\n")
        let third = try transcript("·甲\n2026年9月20日 09:10\n在吗\n\n·甲\n2026年9月20日 09:10\n看到了吗\n\n·乙\n2026年9月20日 09:11\n看到了\n")
        let original = MarkdownNote.render(
            title: "群",
            chatName: nil,
            sceneName: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            transcript: first,
            archiveName: "a.zip",
            timeZone: zone
        )

        guard case .merged(let twice) = MarkdownNote.merge(
            existingMarkdown: original,
            transcript: second,
            archiveName: "b.zip",
            chatName: "群",
            sceneName: "项目周会",
            mergedAt: Date(timeIntervalSince1970: 60),
            timeZone: zone
        ), case .merged(let thrice) = MarkdownNote.merge(
            existingMarkdown: twice,
            transcript: third,
            archiveName: "c.zip",
            chatName: "群",
            sceneName: "项目周会",
            mergedAt: Date(timeIntervalSince1970: 120),
            timeZone: zone
        ) else { return XCTFail("应连续续写同一篇笔记") }

        XCTAssertEqual(thrice.components(separatedBy: "在吗").count - 1, 1)
        XCTAssertEqual(thrice.components(separatedBy: "看到了吗").count - 1, 1)
        XCTAssertTrue(thrice.contains("\n---\n# 群"))
        XCTAssertTrue(thrice.contains("messages: 3"))
        XCTAssertTrue(thrice.contains("chat: \"群\""))
        XCTAssertTrue(thrice.contains("scene: \"项目周会\""))
        XCTAssertTrue(thrice.contains("> 追加记录（1970-01-01 00:02）"))
        XCTAssertFalse(thrice.contains("archives/"))
    }

    func testMergeRemainsCompatibleWithLegacyArchiveHeading() throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        let legacy = """
        ---
        title: "群"
        source: WeChat
        exported: 1970-01-01 00:00
        messages: 1
        archive: "archives/a.zip"
        ---

        # 群

        > 来源：微信 · 原始归档：[a.zip](archives/a.zip)

        ## 聊天记录

        **甲** · 2026-09-20 09:10

        在吗

        > 追加归档：[b.zip](archives/b.zip)（1970-01-01 00:01）
        """
        let body = "·甲\n2026年9月20日 09:10\n在吗\n\n·乙\n2026年9月20日 09:11\n看到了\n"
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: body,
            records: try WeChatTranscriptRecord.parse(body, timeZone: zone)
        )
        let fresh = try XCTUnwrap(MarkdownNote.freshRecords(existingMarkdown: legacy, transcript: transcript, timeZone: zone))
        XCTAssertEqual(fresh.count, 1)
        XCTAssertEqual(fresh[0].sender, "乙")
    }

    func testMergeLeavesUnrelatedAndUnchangedNotesAlone() throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        let body = "·甲\n2026年9月20日 09:10\n第一条\n"
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: body,
            records: try WeChatTranscriptRecord.parse(body, timeZone: zone)
        )
        let generated = MarkdownNote.render(
            title: "群",
            chatName: "群",
            sceneName: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            transcript: transcript,
            archiveName: "a.zip",
            timeZone: zone
        )

        XCTAssertEqual(
            MarkdownNote.merge(
                existingMarkdown: generated,
                transcript: transcript,
                archiveName: "b.zip",
                chatName: "群",
                sceneName: nil,
                mergedAt: Date(),
                timeZone: zone
            ),
            .nothingNew
        )
        XCTAssertEqual(
            MarkdownNote.merge(
                existingMarkdown: "---\ntitle: \"群\"\n---\n# 用户笔记\n",
                transcript: transcript,
                archiveName: "b.zip",
                chatName: "群",
                sceneName: nil,
                mergedAt: Date(),
                timeZone: zone
            ),
            .notApplicable
        )
    }
}
