import Foundation
import Testing
import WeChatBridgeCore
@testable import WeChatBridgeApp

struct DeskCLIRunnerTests {
    @Test("DeskCLIRunner：startSession 在 iTerm2 未运行时自动拉起重试，并在成功后 focus")
    func startSessionRetriesAfterLaunchingITermAndFocuses() async {
        let box = LockedArray<[String]>()
        let attempt = LockedCounter()
        let launched = LockedCounter()

        let runner = DeskCLIRunner(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            fileExists: { _ in true },
            execute: { _, args, _ in
                box.append(args)
                if args.first == "start" {
                    let count = attempt.increment()
                    if count == 1 {
                        return .init(exitCode: 4, stdout: "", stderr: "iTerm2 没开")
                    }
                    let json = #"{"id":"codex-chat","name":"微信·产品群","tool":"codex","path":"/tmp"}"#
                    return .init(exitCode: 0, stdout: json, stderr: "")
                }
                if args.first == "focus" {
                    return .init(exitCode: 0, stdout: "ok", stderr: "")
                }
                return .init(exitCode: 1, stdout: "", stderr: "unexpected")
            },
            launchITerm: {
                _ = launched.increment()
                return true
            }
        )

        let evaluation = await runner.startSession(
            agent: .codex,
            projectPath: "/tmp/群聊（测试）",
            displayName: "微信·产品群",
            openingTask: "请总结聊天记录"
        )

        #expect(evaluation.succeeded == true)
        #expect(evaluation.result?.id == "codex-chat")
        #expect(launched.value == 1)

        let calls = box.snapshot()
        #expect(calls.count == 3)
        #expect(calls[0].first == "start")
        #expect(calls[1].first == "start")
        #expect(calls[2] == ["focus", "codex-chat"])
    }

    @Test("DeskCLIRunner：未检测到 desk-cli 时明确返回失败且不执行子进程")
    func startSessionFailsWhenUnavailable() async {
        let called = LockedCounter()
        let runner = DeskCLIRunner(
            executableURL: URL(fileURLWithPath: "/nonexistent/desk-cli"),
            fileExists: { _ in false },
            execute: { _, _, _ in
                _ = called.increment()
                return .init(exitCode: 0, stdout: "", stderr: "")
            }
        )

        let evaluation = await runner.startSession(
            agent: .agy,
            projectPath: "/tmp",
            displayName: "微信流",
            openingTask: "请总结"
        )
        #expect(evaluation.succeeded == false)
        #expect(called.value == 0)
    }
}

private final class LockedArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []

    func append(_ item: Element) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    func snapshot() -> [Element] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
