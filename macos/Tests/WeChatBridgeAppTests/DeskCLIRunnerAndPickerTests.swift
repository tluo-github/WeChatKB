import Foundation
import Testing
import WeChatBridgeCore
@testable import WeChatBridgeApp

struct DeskCLIRunnerTests {
    private let files = [
        URL(fileURLWithPath: "/tmp/交接/测试群/测试群.md"),
        URL(fileURLWithPath: "/tmp/交接/测试群/attachments/a.png"),
    ]

    @Test("submitInbox：先拉 iTerm2，只调一次 desk-cli inbox，不再调 focus")
    func submitInboxRunsOnceWithoutFocus() async {
        let calls = LockedArray<[String]>()
        let launched = LockedCounter()
        let runner = DeskCLIRunner(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            fileExists: { _ in true },
            execute: { _, args, timeout in
                calls.append(args)
                #expect(timeout == 15)
                return .init(
                    exitCode: 0,
                    stdout: #"{"ok":true,"agent":"claude","skill":"记账","skillSource":"memory","member":"claude-inbox-1","warnings":[]}"#,
                    stderr: ""
                )
            },
            launchITerm: {
                _ = launched.increment()
                return true
            }
        )

        let evaluation = await runner.submitInbox(
            chat: "测试群",
            agent: .claudeCode,
            picking: .newChat,
            metaURL: URL(fileURLWithPath: "/tmp/交接/meta.json"),
            files: files
        )

        #expect(evaluation.succeeded)
        #expect(evaluation.result?.skill == "记账")
        #expect(launched.value == 1)
        let snapshot = calls.snapshot()
        #expect(snapshot.count == 1)
        #expect(snapshot.first?.first == "inbox")
        #expect(snapshot.first?.contains("focus") == false)
        #expect(Array(snapshot.first?.suffix(2) ?? []) == files.map(\.path))
    }

    @Test("submitInbox：退出码 4（iTerm 拉不起来）也不重试，免得海印多收一份")
    func submitInboxDoesNotRetryOnITermFailure() async {
        let attempts = LockedCounter()
        let runner = DeskCLIRunner(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            fileExists: { _ in true },
            execute: { _, _, _ in
                _ = attempts.increment()
                return .init(exitCode: 4, stdout: "", stderr: "iTerm2 没开，也没能拉起来")
            },
            launchITerm: { false }
        )

        let evaluation = await runner.submitInbox(
            chat: "测试群",
            agent: .codex,
            picking: .never,
            metaURL: nil,
            files: files
        )
        #expect(!evaluation.succeeded)
        #expect(evaluation.iTermNotRunning)
        #expect(evaluation.message == "iTerm2 没开，也没能拉起来")
        #expect(attempts.value == 1)
    }

    @Test("submitInbox：没装海印或没有文件时直接失败，不起子进程")
    func submitInboxFailsFastWithoutCLIOrFiles() async {
        let called = LockedCounter()
        let missing = DeskCLIRunner(
            executableURL: URL(fileURLWithPath: "/nonexistent/desk-cli"),
            fileExists: { _ in false },
            execute: { _, _, _ in
                _ = called.increment()
                return .init(exitCode: 0, stdout: "", stderr: "")
            },
            launchITerm: { true }
        )
        let noCLI = await missing.submitInbox(chat: "群", agent: .agy, picking: .never, metaURL: nil, files: files)
        #expect(!noCLI.succeeded)

        let present = DeskCLIRunner(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            fileExists: { _ in true },
            execute: { _, _, _ in
                _ = called.increment()
                return .init(exitCode: 0, stdout: "", stderr: "")
            },
            launchITerm: { true }
        )
        let noFiles = await present.submitInbox(chat: "群", agent: .agy, picking: .never, metaURL: nil, files: [])
        #expect(!noFiles.succeeded)
        #expect(called.value == 0)
    }

    @Test("真实子进程：假 desk-cli 收到的 argv 与拼装的一字不差，JSON 结果能解析")
    func fakeDeskCLIReceivesExactArguments() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wechatflow-fake-desk-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let argvLog = dir.appendingPathComponent("argv.txt")
        let script = dir.appendingPathComponent("desk-cli")
        try """
        #!/bin/sh
        for a in "$@"; do printf '%s\\n' "$a"; done > '\(argvLog.path)'
        printf '%s' '{"ok":true,"pending":true,"agent":"claude","skill":null,"skillSource":null,"inboxDir":"/tmp/inbox/x","member":null,"warnings":[]}'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let tricky = [
            URL(fileURLWithPath: "/tmp/交接/群聊（测试）  O'Neil's/2026  摘要.md"),
            URL(fileURLWithPath: "/tmp/交接/群聊（测试）  O'Neil's/attachments/截图 $HOME `x`.png"),
        ]
        let runner = DeskCLIRunner(executableURL: script, launchITerm: { true })
        let evaluation = await runner.submitInbox(
            chat: "产品群 O'Neil  （全角）",
            agent: .claudeCode,
            picking: .always,
            metaURL: dir.appendingPathComponent("meta.json"),
            files: tricky
        )
        #expect(evaluation.isPending)

        let received = try String(contentsOf: argvLog, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
        #expect(received == DeskCLIBridge.inboxArguments(
            chat: "产品群 O'Neil  （全角）",
            agent: .claudeCode,
            picking: .always,
            metaPath: dir.appendingPathComponent("meta.json").path,
            files: tricky
        ))
    }

    @Test("真实子进程：超时会被杀掉并报中文原因")
    func runProcessTimesOut() throws {
        #expect(throws: (any Error).self) {
            _ = try DeskCLIRunner.runProcess(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["5"],
                timeout: 0.3
            )
        }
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
