import Foundation
import Testing
@testable import WeChatBridgeCore

struct HaiyinBridgeTests {
    // MARK: - haiyin inbox 参数

    @Test("inbox 参数：特殊群名与路径原样进 argv，固定传 --agent claude、不再传 --pick")
    func inboxArgumentsKeepSpecialCharacters() {
        let dir = "/private/tmp/微信流 交接/群聊（测试）  O'Neil's  笔记"
        let md = URL(fileURLWithPath: "\(dir)/2026  群聊'摘要'（全角）.md")
        let photo = URL(fileURLWithPath: "\(dir)/attachments/截图 1.png")
        let chat = "产品群 O'Neil  （全角）"

        let args = HaiyinBridge.inboxArguments(
            chat: chat,
            metaPath: "/private/tmp/微信流 交接/meta.json",
            files: [md, photo]
        )
        #expect(args == [
            "inbox",
            "--source", "wechatflow",
            "--chat", chat,
            "--agent", "claude",
            "--json",
            "--meta", "/private/tmp/微信流 交接/meta.json",
            "--",
            md.path,
            photo.path,
        ])
        #expect(!args.contains("--pick"))

        let withoutMeta = HaiyinBridge.inboxArguments(chat: "群", metaPath: nil, files: [md])
        #expect(withoutMeta[5] == "--agent")
        #expect(withoutMeta[6] == "claude")
        #expect(!withoutMeta.contains("--pick"))
        #expect(!withoutMeta.contains("--meta"))
        let emptyMeta = HaiyinBridge.inboxArguments(chat: "群", metaPath: "", files: [md])
        #expect(emptyMeta[5] == "--agent")
        #expect(emptyMeta[6] == "claude")
        #expect(!emptyMeta.contains("--pick"))
        #expect(!emptyMeta.contains("--meta"))
    }

    // MARK: - 交哪些文件、群名

    @Test("交给海印的文件：只收 md 和本次新增附件，排除 archives/ 里的 zip，去重、按路径排序")
    func inboxFilesCollectMarkdownAndAddedAttachmentsOnly() {
        let md = URL(fileURLWithPath: "/x/项目群/项目群.md")
        let attachments = URL(fileURLWithPath: "/x/项目群/attachments", isDirectory: true)
        let files = HaiyinBridge.inboxFiles(
            markdownURLs: [md, md, URL(fileURLWithPath: "/x/项目群/archives/a.zip")],
            addedAttachments: [
                attachments.appendingPathComponent("b 10.png"),
                attachments.appendingPathComponent("b 2.png"),
                attachments.appendingPathComponent("b 2.png"),
                attachments.appendingPathComponent("子目录/c.jpg"),
                URL(fileURLWithPath: "/x/项目群/archives/聊天记录.zip"),
            ]
        )
        let paths = files.map(\.path)
        #expect(paths.first == md.path)
        #expect(paths.count == 4)
        #expect(!paths.contains { $0.contains("/archives/") })
        #expect(Set(paths) == [
            md.path,
            "/x/项目群/attachments/b 2.png",
            "/x/项目群/attachments/b 10.png",
            "/x/项目群/attachments/子目录/c.jpg",
        ])
        // 按自然顺序：「b 2」排在「b 10」前面。
        #expect(paths.firstIndex(of: "/x/项目群/attachments/b 2.png")! < paths.firstIndex(of: "/x/项目群/attachments/b 10.png")!)
    }

    @Test("群名：优先窗口标题（压平换行），其次 md 文件名，都没有用兜底")
    func chatNameFallbacks() {
        let md = URL(fileURLWithPath: "/x/家长群/家长群.md")
        #expect(HaiyinBridge.chatName(groupName: " 产品\n讨论群 ", markdownURLs: [md]) == "产品 讨论群")
        #expect(HaiyinBridge.chatName(groupName: "  \n ", markdownURLs: [md]) == "家长群")
        #expect(HaiyinBridge.chatName(groupName: nil, markdownURLs: []) == "微信聊天")
    }

    // MARK: - --meta

    @Test("meta.json：时间带时区的 ISO 8601，发送人排序，缺的字段不写")
    func metaEncoding() throws {
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let start = Date(timeIntervalSince1970: 1_788_000_000)
        let end = start.addingTimeInterval(3600)
        let meta = HaiyinInboxMeta(
            chat: "测试群",
            start: start,
            end: end,
            senders: ["乙", "甲"],
            messageCount: 12,
            timeZone: shanghai
        )
        let json = try #require(
            try JSONSerialization.jsonObject(with: meta.encoded()) as? [String: Any]
        )
        #expect(json["chat"] as? String == "测试群")
        #expect(json["senders"] as? [String] == ["乙", "甲"].sorted())
        #expect(json["messageCount"] as? Int == 12)
        let range = try #require(json["timeRange"] as? [String: String])
        #expect(range["start"] == "2026-08-29T18:40:00+08:00")
        #expect(range["end"] == "2026-08-29T19:40:00+08:00")

        let bare = try #require(
            try JSONSerialization.jsonObject(with: HaiyinInboxMeta(chat: "群").encoded()) as? [String: Any]
        )
        #expect(Set(bare.keys) == ["chat"])
    }

    // MARK: - 返回结果判定

    @Test("ok：解析全部字段，skillSource 认得四种取值")
    func evaluateSuccess() {
        let json = """
        {"ok":true,"agent":"claude","skill":"记账","skillSource":"memory","workspace":"/Users/x/账本",
         "inboxDir":"/Users/x/Documents/海印/inbox/20261213-180000-测试群","member":"claude-inbox-1","warnings":["工作目录不存在，已退回默认"]}
        """
        let evaluation = HaiyinBridge.evaluateInboxResult(exitCode: 0, stdout: json, stderr: "")
        #expect(evaluation.succeeded)
        #expect(!evaluation.isPending)
        #expect(evaluation.result == HaiyinInboxResult(
            ok: true,
            agent: "claude",
            skill: "记账",
            skillSource: .memory,
            workspace: "/Users/x/账本",
            inboxDir: "/Users/x/Documents/海印/inbox/20261213-180000-测试群",
            member: "claude-inbox-1",
            warnings: ["工作目录不存在，已退回默认"]
        ))
        #expect(HaiyinBridge.successSummary(for: evaluation) == "已在海印开好会话 · 技能：%@（按群记住的）".replacingOccurrences(of: "%@", with: "记账"))
    }

    @Test("pending：等站长点选，技能/成员为 null")
    func evaluatePending() {
        let json = #"{"ok":true,"pending":true,"agent":"claude","skill":null,"skillSource":null,"workspace":null,"inboxDir":"/tmp/inbox/1","member":null,"warnings":[]}"#
        let evaluation = HaiyinBridge.evaluateInboxResult(exitCode: 0, stdout: json, stderr: "")
        #expect(evaluation.succeeded)
        #expect(evaluation.isPending)
        #expect(evaluation.result?.member == nil)
        #expect(HaiyinBridge.successSummary(for: evaluation) == "已交给海印，请在海印里选技能")
    }

    @Test("成功提示：AI 自选、点选、指定、未知来源")
    func successSummaries() {
        func summary(_ json: String) -> String {
            HaiyinBridge.successSummary(for: HaiyinBridge.evaluateInboxResult(exitCode: 0, stdout: json, stderr: ""))
        }
        #expect(summary(#"{"ok":true,"skill":null,"skillSource":"auto"}"#) == "已在海印开好会话 · 让 AI 自己选技能")
        #expect(summary(#"{"ok":true,"skill":"  "}"#) == "已在海印开好会话 · 让 AI 自己选技能")
        #expect(summary(#"{"ok":true,"skill":"tf","skillSource":"picked"}"#) == "已在海印开好会话 · 技能：tf（你选的）")
        #expect(summary(#"{"ok":true,"skill":"tf","skillSource":"specified"}"#) == "已在海印开好会话 · 技能：tf（指定）")
        // 不认识的 skillSource 不能让整条结果解析失败。
        #expect(summary(#"{"ok":true,"skill":"tf","skillSource":"新花样"}"#) == "已在海印开好会话 · 技能：tf")
        #expect(summary("开好了") == "已交给海印")
    }

    @Test("失败：ok:false、非 0 退出带 JSON、只有 stderr、退出码 4、前面夹杂提示文字")
    func evaluateFailures() {
        let okFalse = HaiyinBridge.evaluateInboxResult(
            exitCode: 0,
            stdout: #"{"ok":false,"error":"找不到技能 记账"}"#,
            stderr: ""
        )
        #expect(!okFalse.succeeded)
        #expect(okFalse.message == "找不到技能 记账")

        let jsonError = HaiyinBridge.evaluateInboxResult(
            exitCode: 2,
            stdout: #"{"ok":false,"message":"参数缺少 --chat"}"#,
            stderr: "usage: ..."
        )
        #expect(!jsonError.succeeded)
        #expect(jsonError.message == "参数缺少 --chat")
        #expect(!jsonError.iTermNotRunning)

        let stderrOnly = HaiyinBridge.evaluateInboxResult(exitCode: 1, stdout: "", stderr: "\n复制材料失败：磁盘已满\n")
        #expect(stderrOnly.message == "复制材料失败：磁盘已满")

        let iTerm = HaiyinBridge.evaluateInboxResult(
            exitCode: 4,
            stdout: #"{"ok":false,"error":"iTerm2 没开，也没能拉起来"}"#,
            stderr: ""
        )
        #expect(!iTerm.succeeded)
        #expect(iTerm.iTermNotRunning)
        #expect(iTerm.message == "iTerm2 没开，也没能拉起来")

        let noisy = HaiyinBridge.evaluateInboxResult(
            exitCode: 0,
            stdout: "正在收件…\n{\"ok\":true,\"skill\":\"tf\",\"skillSource\":\"memory\",\"member\":\"m1\"}\n",
            stderr: ""
        )
        #expect(noisy.succeeded)
        #expect(noisy.result?.member == "m1")
    }

    // MARK: - 找 haiyin

    @Test("优先找软链，再找按标识定位的海印和两个常规安装目录，重复路径只保留第一次")
    func executableSearchOrder() {
        #expect(HaiyinBridge.haiyinBundleIdentifier == "local.luotao.haiyin")
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        let app = URL(fileURLWithPath: "/Volumes/Tools/海印.app", isDirectory: true)
        let paths = HaiyinBridge.candidateExecutableURLs(
            homeDirectory: home,
            extraAppBundleURLs: [app, app]
        ).map(\.path)
        #expect(paths == [
            "/Users/test/.haiyin/bin/haiyin",
            "/Volumes/Tools/海印.app/Contents/MacOS/haiyin",
            "/Applications/海印.app/Contents/MacOS/haiyin",
            "/Users/test/Applications/海印.app/Contents/MacOS/haiyin",
        ])
    }

    @Test("没有软链时能回退找到海印.app 内置的 haiyin")
    func fallbackToBundledHaiyinCLI() {
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        let appCLI = URL(fileURLWithPath: "/Applications/海印.app/Contents/MacOS/haiyin")

        let resolved = HaiyinBridge.defaultExecutableURL(
            homeDirectory: home,
            isExecutable: { $0.path == appCLI.path }
        )
        #expect(resolved.path == appCLI.path)

        let link = home.appendingPathComponent(".haiyin/bin/haiyin")
        let preferred = HaiyinBridge.defaultExecutableURL(
            homeDirectory: home,
            isExecutable: { $0.path == link.path || $0.path == appCLI.path }
        )
        #expect(preferred.path == link.path)
    }
}
