import Foundation
import Testing
@testable import WeChatBridgeCore

struct DeskCLIBridgeTests {
    @Test("工作目录与会话显示名计算")
    func workingDirectoryAndDisplayName() {
        let md1 = URL(fileURLWithPath: "/Users/luotao/Documents/微信流/产品讨论群/产品讨论群.md")
        let md2 = URL(fileURLWithPath: "/Users/luotao/Documents/微信流/另一个群/另一个群.md")

        #expect(
            DeskCLIBridge.workingDirectory(for: [md1], fallbackFolderPath: "/Users/luotao/Documents/微信流")
                == "/Users/luotao/Documents/微信流/产品讨论群"
        )
        #expect(
            DeskCLIBridge.workingDirectory(for: [md1, md2], fallbackFolderPath: "/Users/luotao/Documents/微信流")
                == "/Users/luotao/Documents/微信流"
        )
        #expect(
            DeskCLIBridge.workingDirectory(for: [URL(fileURLWithPath: "/tmp/a.zip")], fallbackFolderPath: "/Users/luotao/Documents/微信流")
                == "/Users/luotao/Documents/微信流"
        )

        #expect(DeskCLIBridge.sessionDisplayName(chatName: "产品讨论群") == "微信·产品讨论群")
        #expect(DeskCLIBridge.sessionDisplayName(chatName: "  \n ") == "微信流")
        #expect(DeskCLIBridge.sessionDisplayName(chatName: nil) == "微信流")
    }

    @Test("拼装 payload、start 与 focus 参数时完整保留特殊路径字符")
    func specialCharactersInPathsAndArguments() {
        let trickyDir = "/Users/luotao/Documents/微信流/群聊（测试）  O'Neil's  笔记"
        let mdURL = URL(fileURLWithPath: "\(trickyDir)/2026  群聊'摘要'（全角）.md")
        let attachURL = URL(fileURLWithPath: "\(trickyDir)/attachments", isDirectory: true)

        let payload = DeskCLIBridge.buildPayload(
            prompt: "第一行要求\n第二行要求",
            fileURLs: [mdURL],
            attachmentDirectories: [attachURL]
        )
        #expect(!payload.contains("\n"))
        #expect(payload.contains("第一行要求 第二行要求"))
        #expect(payload.contains("`\(mdURL.path)`"))
        #expect(payload.contains("`\(attachURL.path)`"))

        let startArgs = DeskCLIBridge.startArguments(
            agent: .claudeCode,
            projectPath: trickyDir,
            displayName: "微信·群聊（测试）",
            openingTask: payload
        )
        #expect(startArgs == [
            "start",
            "claude",
            "--project",
            trickyDir,
            "--role",
            "none",
            "--name",
            "微信·群聊（测试）",
            "--json",
            "--",
            payload,
        ])

        #expect(DeskCLIBridge.focusArguments(target: "claude-wechat") == ["focus", "claude-wechat"])
    }

    @Test("desk-cli start 执行结果判定")
    func evaluateStartResults() {
        let okJSON = """
        {
          "id": "codex-chat",
          "name": "微信·产品群",
          "tool": "codex",
          "path": "/Users/luotao/Documents/微信流/产品群",
          "sessionId": "UUID-1"
        }
        """
        let startOK = DeskCLIBridge.evaluateStartResult(exitCode: 0, stdout: okJSON, stderr: "")
        #expect(startOK.succeeded == true)
        #expect(startOK.result?.id == "codex-chat")
        #expect(startOK.result?.displayName == "微信·产品群")
        #expect(startOK.iTermNotRunning == false)

        let startNoITerm = DeskCLIBridge.evaluateStartResult(exitCode: 4, stdout: "", stderr: "iTerm2 没开")
        #expect(startNoITerm.succeeded == false)
        #expect(startNoITerm.iTermNotRunning == true)

        let startErr = DeskCLIBridge.evaluateStartResult(exitCode: 1, stdout: "", stderr: "找不到账号")
        #expect(startErr.succeeded == false)
        #expect(startErr.message == "找不到账号")
    }

    @Test("没有软链时能回退找到海印.app 内置的 desk-cli")
    func fallbackToBundledHaiyinCLI() {
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        let appCLI = URL(fileURLWithPath: "/Applications/海印.app/Contents/MacOS/desk-cli")

        let resolved = DeskCLIBridge.defaultExecutableURL(
            homeDirectory: home,
            isExecutable: { $0.path == appCLI.path }
        )
        #expect(resolved.path == appCLI.path)

        let link = home.appendingPathComponent(".agent-desk/bin/desk-cli")
        let preferred = DeskCLIBridge.defaultExecutableURL(
            homeDirectory: home,
            isExecutable: { $0.path == link.path || $0.path == appCLI.path }
        )
        #expect(preferred.path == link.path)
    }
}
