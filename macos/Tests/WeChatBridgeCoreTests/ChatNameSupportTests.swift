import Foundation
import XCTest
@testable import WeChatBridgeCore

final class ChatNameSupportTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(
            "wechatbridge-chatname-tests-" + UUID().uuidString,
            isDirectory: true
        )
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    // MARK: - 别名记忆读写与命中

    func testAliasMemoryRoundTripsResolvesAndCleansUp() throws {
        var aliases = ChatNameAliases()
        aliases.record(detected: "〇〇•", confirmed: "西瓜虫")
        aliases.record(detected: "  Project Alpha ", confirmed: "核心项目群")

        // JSON 持久化读写无损
        let encoded = try JSONEncoder().encode(aliases)
        let decoded = try JSONDecoder().decode(ChatNameAliases.self, from: encoded)
        XCTAssertEqual(decoded, aliases)

        // 命中不区分大小写与首尾空白
        XCTAssertEqual(decoded.resolve("〇〇•"), "西瓜虫")
        XCTAssertEqual(decoded.resolve("project alpha"), "核心项目群")
        XCTAssertNil(decoded.resolve("未知会话"))

        // 链式别名解析与防环
        var chained = decoded
        chained.record(detected: "西瓜虫", confirmed: "西瓜虫（好友）")
        XCTAssertEqual(chained.resolve("〇〇•"), "西瓜虫（好友）")

        // 成环不死循环
        var cyclic = ChatNameAliases()
        cyclic.record(detected: "A", confirmed: "B")
        cyclic.record(detected: "B", confirmed: "A")
        XCTAssertNotNil(cyclic.resolve("A"))

        // 用户把名字改回与自动识别一致时，清除过时映射
        var reverted = decoded
        reverted.record(detected: "〇〇•", confirmed: "〇〇•")
        XCTAssertNil(reverted.resolve("〇〇•"))

        // 一次性时间戳兜底名不应作为别名源持久化
        var transient = ChatNameAliases()
        transient.record(detected: "微信聊天-20261213-1830", confirmed: "西瓜虫")
        transient.record(detected: "WeChat Chat-20261213-1830", confirmed: "西瓜虫")
        XCTAssertTrue(transient.isEmpty)
    }

    // MARK: - 已有聊天文件夹扫描、排序与过滤

    func testKnowledgeBaseFoldersListsNewestFirstUsingNoteModificationDate() throws {
        let oldDir = root.appendingPathComponent("老项目群", isDirectory: true)
        let recentDir = root.appendingPathComponent("西瓜虫", isDirectory: true)
        let middleDir = root.appendingPathComponent("产品研发群", isDirectory: true)
        let hiddenDir = root.appendingPathComponent(".hidden", isDirectory: true)
        let plainFile = root.appendingPathComponent("README.md")

        for dir in [oldDir, recentDir, middleDir, hiddenDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("ignore".utf8).write(to: plainFile)

        let tOld = Date(timeIntervalSince1970: 1_700_000_000)
        let tMid = Date(timeIntervalSince1970: 1_700_050_000)
        let tNewNote = Date(timeIntervalSince1970: 1_700_100_000)

        let recentNote = recentDir.appendingPathComponent("西瓜虫.md")
        try Data("# 西瓜虫".utf8).write(to: recentNote)

        // 目录 mtime 本身故意设旧，但内部 .md mtime 最新：扫描应取两者较大值，确保「西瓜虫」排第一。
        try fm.setAttributes([.modificationDate: tOld], ofItemAtPath: oldDir.path)
        try fm.setAttributes([.modificationDate: tMid], ofItemAtPath: middleDir.path)
        try fm.setAttributes([.modificationDate: tOld], ofItemAtPath: recentDir.path)
        try fm.setAttributes([.modificationDate: tNewNote], ofItemAtPath: recentNote.path)

        let listed = KnowledgeBaseFolders.list(in: root)
        XCTAssertEqual(listed.map(\.name), ["西瓜虫", "产品研发群", "老项目群"])
        XCTAssertTrue(listed[0].hasNote)
        XCTAssertFalse(listed[1].hasNote)
    }

    func testKnowledgeBaseFoldersFilterRanksExactThenPrefixThenContains() {
        let now = Date()
        let folders = [
            KnowledgeBaseFolder(name: "华东西瓜虫群", url: root.appendingPathComponent("华东西瓜虫群"), modifiedAt: now, hasNote: true),
            KnowledgeBaseFolder(name: "西瓜虫工作号", url: root.appendingPathComponent("西瓜虫工作号"), modifiedAt: now.addingTimeInterval(-60), hasNote: true),
            KnowledgeBaseFolder(name: "西瓜虫", url: root.appendingPathComponent("西瓜虫"), modifiedAt: now.addingTimeInterval(-120), hasNote: true),
            KnowledgeBaseFolder(name: "其他群", url: root.appendingPathComponent("其他群"), modifiedAt: now.addingTimeInterval(-10), hasNote: true),
        ]

        // 空查询保持原顺序（最近修改倒序）
        XCTAssertEqual(KnowledgeBaseFolders.filter(folders, query: "  ").map(\.name), folders.map(\.name))

        // 关键字过滤：完全匹配 > 前缀匹配 > 包含匹配
        XCTAssertEqual(
            KnowledgeBaseFolders.filter(folders, query: "西瓜虫").map(\.name),
            ["西瓜虫", "西瓜虫工作号", "华东西瓜虫群"]
        )
    }

    // MARK: - 修准后的聊天名识别边界用例

    func testGroupTitleParserRejectsTrafficLightCircleNoiseAndKeepsRealTitle() {
        // 核实「〇〇•」等窗口红黄绿圆点/图标误识别均被拒收
        for noise in ["〇〇•", "〇〇", "〇•", "OO•", "oO•", "OOO", "○●•", "•••", "…"] {
            XCTAssertFalse(GroupTitleParser.isPlausibleName(noise), "应拒绝图标噪点：\(noise)")
        }
        // 含「〇」但带真实汉字/字母的合法名称仍应保留
        XCTAssertTrue(GroupTitleParser.isPlausibleName("二〇〇八级同学群"))
        XCTAssertTrue(GroupTitleParser.isPlausibleName("西瓜虫"))
        XCTAssertTrue(GroupTitleParser.isPlausibleName("G"))

        // 复现真实故障：左上角红黄绿交通灯被 OCR 识成「〇〇•」(minX: 0.02, midY: 0.94)，
        // 旧逻辑会被它抬高 top=0.94 导致真正的聊天标题「西瓜虫」(midY: 0.81) 被过滤掉。
        let linesWithTrafficLights: [GroupTitleParser.Line] = [
            .init(text: "〇〇•", minX: 0.02, midY: 0.94),
            .init(text: "Q 搜索", minX: 0.09, midY: 0.79),
            .init(text: "文件传输助手", minX: 0.13, midY: 0.47),
            .init(text: "西瓜虫", minX: 0.36, midY: 0.81),
            .init(text: "G", minX: 0.91, midY: 0.81),
            .init(text: "•••", minX: 0.95, midY: 0.81),
        ]
        XCTAssertEqual(GroupTitleParser.parse(linesWithTrafficLights)?.name, "西瓜虫")

        // 当标题栏本身没有文字且左上角出现「〇〇•」时，必须返回 nil，绝不把「〇〇•」或下方系统提示当聊天名。
        let linesWithoutTitle: [GroupTitleParser.Line] = [
            .init(text: "〇〇•", minX: 0.02, midY: 0.94),
            .init(text: "Q 搜索", minX: 0.09, midY: 0.79),
            .init(text: "文件传输助手", minX: 0.13, midY: 0.47),
            .init(text: "G", minX: 0.91, midY: 0.81),
            .init(text: "“某某”与群里其他人都不是朋友关系，请注意隐私安全", minX: 0.46, midY: 0.56),
        ]
        XCTAssertNil(GroupTitleParser.parse(linesWithoutTitle))

        // 独立弹出的聊天窗口（无搜索框）：标题在较靠左位置（minX: 0.14）仍能准确识别。
        let detachedWindowLines: [GroupTitleParser.Line] = [
            .init(text: "〇〇•", minX: 0.02, midY: 0.93),
            .init(text: "西瓜虫", minX: 0.14, midY: 0.82),
            .init(text: "•••", minX: 0.92, midY: 0.82),
        ]
        XCTAssertEqual(GroupTitleParser.parse(detachedWindowLines)?.name, "西瓜虫")
    }

    // MARK: - ChatNameResolver 综合建议逻辑

    func testChatNameResolverUsesAliasMemoryAndMatchesUniqueExistingPrivateChatFolder() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let body = """
        ·站长
        2026年12月13日 19:00
        帮我看下这个方案

        ·西瓜虫
        2026年12月13日 19:02
        好，我晚上发你
        """
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: body,
            records: try WeChatTranscriptRecord.parse(body, timeZone: zone)
        )
        let folders = [
            KnowledgeBaseFolder(name: "西瓜虫", url: root.appendingPathComponent("西瓜虫"), modifiedAt: Date(), hasNote: true),
            KnowledgeBaseFolder(name: "产品群", url: root.appendingPathComponent("产品群"), modifiedAt: Date(), hasNote: true),
        ]

        // 1. 若历史别名已记住「〇〇• → 西瓜虫」，即使再次传进「〇〇•」也能立刻命中记忆。
        var aliases = ChatNameAliases()
        aliases.record(detected: "〇〇•", confirmed: "西瓜虫")
        let fromAlias = ChatNameResolver.suggest(
            detectedChatName: "〇〇•",
            transcript: transcript,
            existingFolders: folders,
            aliases: aliases,
            timeZone: zone
        )
        XCTAssertEqual(fromAlias.suggestedName, "西瓜虫")
        XCTAssertEqual(fromAlias.matchedAliasFrom, "〇〇•")
        XCTAssertTrue(fromAlias.matchedExistingFolder)

        // 2. 无别名且自动识别出了未记录的噪点「〇〇•」：丢弃噪点，从私聊参与者中唯一命中已有目录「西瓜虫」。
        let fromExistingFolder = ChatNameResolver.suggest(
            detectedChatName: "〇〇•",
            transcript: transcript,
            existingFolders: folders,
            aliases: ChatNameAliases(),
            timeZone: zone
        )
        XCTAssertEqual(fromExistingFolder.suggestedName, "西瓜虫")
        XCTAssertNil(fromExistingFolder.matchedAliasFrom)
        XCTAssertTrue(fromExistingFolder.matchedExistingFolder)

        // 3. 当知识库里同时存在两位发送人同名目录时，不乱猜，退回「站长与西瓜虫的聊天」。
        let ambiguousFolders = folders + [
            KnowledgeBaseFolder(name: "站长", url: root.appendingPathComponent("站长"), modifiedAt: Date(), hasNote: true),
        ]
        let ambiguous = ChatNameResolver.suggest(
            detectedChatName: nil,
            transcript: transcript,
            existingFolders: ambiguousFolders,
            aliases: ChatNameAliases(),
            timeZone: zone
        )
        XCTAssertEqual(ambiguous.suggestedName, "站长与西瓜虫的聊天")
        XCTAssertFalse(ambiguous.matchedExistingFolder)

        // 4. 若用户曾把「站长与西瓜虫的聊天」归并到「西瓜虫」，下次即使没识别出标题也能自动预填「西瓜虫」。
        var fallbackAlias = ChatNameAliases()
        fallbackAlias.record(detected: "站长与西瓜虫的聊天", confirmed: "西瓜虫")
        let fromFallbackAlias = ChatNameResolver.suggest(
            detectedChatName: nil,
            transcript: transcript,
            existingFolders: ambiguousFolders,
            aliases: fallbackAlias,
            timeZone: zone
        )
        XCTAssertEqual(fromFallbackAlias.suggestedName, "西瓜虫")
        XCTAssertEqual(fromFallbackAlias.matchedAliasFrom, "站长与西瓜虫的聊天")

        // 5. 既无标题也无发送人：时间兜底名且不记别名源。
        let now = Date(timeIntervalSince1970: 1_797_157_800) // 2026-12-13 18:30 +08:00
        let emptySuggestion = ChatNameResolver.suggest(
            detectedChatName: nil,
            transcript: nil,
            existingFolders: folders,
            aliases: ChatNameAliases(),
            now: now,
            timeZone: zone
        )
        XCTAssertEqual(emptySuggestion.suggestedName, "微信聊天-20261213-1830")
        XCTAssertNil(emptySuggestion.aliasSource)
    }
}
