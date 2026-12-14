import Foundation
import Testing
import WeChatBridgeCore
@testable import WeChatBridgeApp

@MainActor
struct ChatNameConfirmTests {
    @Test("Preferences：每次导出前确认会话名默认开启，开关与别名记忆可持久化")
    func preferencesDefaultsAndPersistence() {
        let suiteName = "com.wechatkb.tests.chatname.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = Preferences(defaults: defaults)
        #expect(prefs.confirmChatNameBeforeExport == true)
        #expect(prefs.chatNameAliases.isEmpty)

        prefs.confirmChatNameBeforeExport = false
        prefs.recordChatNameAlias(detected: "〇〇•", confirmed: "西瓜虫")

        let reloaded = Preferences(defaults: defaults)
        #expect(reloaded.confirmChatNameBeforeExport == false)
        #expect(reloaded.chatNameAliases.resolve("〇〇•") == "西瓜虫")
    }

    @Test("ChatNameConfirmState：初始把命中已有目录置顶，输入关键字后实时过滤与键盘高亮")
    func confirmStateInitialOrderingAndFiltering() {
        let now = Date()
        let root = URL(fileURLWithPath: "/tmp/微信流", isDirectory: true)
        let folders = [
            KnowledgeBaseFolder(name: "产品研发群", url: root.appendingPathComponent("产品研发群"), modifiedAt: now, hasNote: true),
            KnowledgeBaseFolder(name: "西瓜虫", url: root.appendingPathComponent("西瓜虫"), modifiedAt: now.addingTimeInterval(-3600), hasNote: true),
            KnowledgeBaseFolder(name: "西瓜虫工作号", url: root.appendingPathComponent("西瓜虫工作号"), modifiedAt: now.addingTimeInterval(-7200), hasNote: true),
        ]
        let state = ChatNameConfirmState(request: .init(
            initialName: "西瓜虫",
            matchedAliasFrom: "〇〇•",
            destinationLabel: "微信流",
            existingFolders: folders
        ))

        // 尚未手动编辑前：显示全部目录，且把命中的「西瓜虫」置顶
        #expect(state.isFiltering == false)
        #expect(state.displayedFolders.map(\.name) == ["西瓜虫", "产品研发群", "西瓜虫工作号"])
        #expect(state.matchingExistingFolder?.name == "西瓜虫")

        // 手动输入关键字后：实时过滤并按匹配度排列
        state.updateText("西瓜")
        #expect(state.isFiltering == true)
        #expect(state.displayedFolders.map(\.name) == ["西瓜虫", "西瓜虫工作号"])

        // 键盘 ↓ / ↑ 移动高亮
        state.moveHighlight(by: 1)
        #expect(state.highlightedFolder?.name == "西瓜虫")
        state.moveHighlight(by: 1)
        #expect(state.highlightedFolder?.name == "西瓜虫工作号")
        state.moveHighlight(by: -1)
        #expect(state.highlightedFolder?.name == "西瓜虫")
        state.moveHighlight(by: -1)
        #expect(state.highlightedFolder == nil)

        // 清空输入恢复展示全部目录
        state.clearText()
        #expect(state.isFiltering == false)
        #expect(state.displayedFolders.count == 3)
    }
}
