import Foundation
import Testing
import WeChatBridgeCore
@testable import WeChatBridgeApp

/// 与本机真实海印联调：默认跳过。
///
///     WECHATKB_E2E_HAIYIN=never swift test --filter HaiyinEndToEndTests
///
/// 取值 never / newChat / always 对应技能面板三档；`WECHATKB_E2E_CHAT` 可换群名，设成空串模拟读不到群名；
/// `WECHATKB_E2E_KB` 指定知识库根目录（不设就用临时目录，海印会把临时目录里的材料复制一份）。
/// 走的是「到海印处理」同一条路：临时导出 → meta.json → 真实 `desk-cli inbox`，
/// 会真的在 iTerm2 新开 AI 会话（或弹出海印技能面板）。
struct HaiyinEndToEndTests {
    private static let mode = ProcessInfo.processInfo.environment["WECHATKB_E2E_HAIYIN"]

    /// 与 KnowledgeDeliveryTests 相同的微信导出：三条消息 + 一个附件。
    private let storedZIP = "UEsDBBQAAAgAAMBAJV0fGRySiQAAAIkAAAAQAAAA6IGK5aSp6K6w5b2VLnR4dMK355SyCjIwMjblubQ55pyINeaXpSAwODowNQrkvaDlpb0K56ys5LqM6KGMCgrCt+S5mQoyMDI25bm0OeaciDXml6UgMDg6MDUK5L2g5aW9CuesrOS6jOihjAoKwrfnlLIKMjAyNuW5tDnmnIg15pelIDA4OjA2CmltYWdlcy9waG90by5wbmcKUEsDBBQAAAAAAMBAJV2KfiaRIAAAACAAAAAQAAAAaW1hZ2VzL3Bob3RvLnBuZwABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fUEsBAhQDFAAACAAAwEAlXR8ZHJKJAAAAiQAAABAAAAAAAAAAAAAAAIABAAAAAOiBiuWkqeiusOW9lS50eHRQSwECFAMUAAAAAADAQCVdin4mkSAAAAAgAAAAEAAAAAAAAAAAAAAAgAG3AAAAaW1hZ2VzL3Bob3RvLnBuZ1BLBQYAAAAAAgACAHwAAAAFAQAAAAA="

    @Test("联调：到海印处理（真实 desk-cli）", .enabled(if: mode != nil))
    func handOffToRealHaiyin() async throws {
        let picking = HaiyinSkillPicking(rawValue: Self.mode ?? "") ?? .never
        let environment = ProcessInfo.processInfo.environment
        let rawChat = environment["WECHATKB_E2E_CHAT"] ?? "微信流联调测试群"
        let chat: String? = rawChat.isEmpty ? nil : rawChat

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wechatflow-haiyin-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // 不删 root：海印会在这里的知识库文件夹里开 AI；测完手动移进废纸篓。
        print("E2E 知识库: \(root.path)")
        let zip = root.appendingPathComponent("聊天记录.zip")
        try #require(Data(base64Encoded: storedZIP)).write(to: zip)

        let staging = root.appendingPathComponent("staging", isDirectory: true)
        let knowledgeBase = environment["WECHATKB_E2E_KB"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? root.appendingPathComponent("微信流", isDirectory: true)
        try FileManager.default.createDirectory(at: knowledgeBase, withIntermediateDirectories: true)
        let handoff = try HaiyinHandoff.prepare(
            urls: [zip],
            groupName: chat,
            folderPath: knowledgeBase.path,
            subfolder: "",
            staging: staging
        )
        let runner = DeskCLIRunner()
        #expect(runner.isAvailable)

        let started = Date()
        let evaluation = await runner.submitInbox(
            chat: handoff.chat,
            agent: .claudeCode,
            picking: picking,
            metaURL: handoff.metaURL,
            files: handoff.files
        )
        let seconds = Date().timeIntervalSince(started)

        print("E2E desk-cli: \(runner.executableURL.path)")
        print("E2E 参数: \(DeskCLIBridge.inboxArguments(chat: handoff.chat, agent: .claudeCode, picking: picking, metaPath: handoff.metaURL.path, files: handoff.files).joined(separator: " | "))")
        print("E2E 聊天名: \(handoff.chat)  md: \(handoff.markdownURLs.map(\.path))")
        print("E2E 用时: \(String(format: "%.1f", seconds)) 秒")
        print("E2E 结果: succeeded=\(evaluation.succeeded) pending=\(evaluation.isPending) message=\(evaluation.message ?? "-")")
        if let result = evaluation.result {
            print("E2E 返回: skill=\(result.skill ?? "null") skillSource=\(result.skillSource?.rawValue ?? "null") member=\(result.member ?? "null") workspace=\(result.workspace ?? "null") inboxDir=\(result.inboxDir ?? "null") warnings=\(result.warnings)")
        }
        print("E2E 提示: \(DeskCLIBridge.successSummary(for: evaluation))")

        #expect(evaluation.succeeded)
        #expect(seconds < 15)
        // 海印不再复制：inboxDir 就是 md 所在文件夹，AI 在那里开。
        if !evaluation.isPending, let inboxDir = evaluation.result?.inboxDir {
            #expect(
                URL(fileURLWithPath: inboxDir).resolvingSymlinksInPath().path
                    == handoff.markdownURLs[0].deletingLastPathComponent().resolvingSymlinksInPath().path
            )
        }
    }
}
