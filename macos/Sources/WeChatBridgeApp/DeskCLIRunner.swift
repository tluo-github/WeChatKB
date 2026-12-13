import AppKit
import Foundation
import WeChatBridgeCore

/// 负责探测与静默调用本机海印的 `desk-cli`（优先 `~/.agent-desk/bin/desk-cli`，找不到则查找 `海印.app` 内置）。
final class DeskCLIRunner: Sendable {
    struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    typealias Executor = @Sendable (URL, [String], TimeInterval) throws -> ProcessOutput
    typealias ITermLauncher = @Sendable () async -> Bool

    /// 未显式指定路径时每次现查，支持 DMG 直接安装 `海印.app` 以及运行期间新装海印。
    private let fixedExecutableURL: URL?
    var executableURL: URL {
        if let fixedExecutableURL {
            return fixedExecutableURL
        }
        let extraApps: [URL]
        if let located = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: DeskCLIBridge.haiyinBundleIdentifier
        ) {
            extraApps = [located]
        } else {
            extraApps = []
        }
        return DeskCLIBridge.defaultExecutableURL(
            extraAppBundleURLs: extraApps,
            isExecutable: fileExists
        )
    }
    private let fileExists: @Sendable (URL) -> Bool
    private let execute: Executor
    private let launchITerm: ITermLauncher

    init(
        executableURL: URL? = nil,
        fileExists: @escaping @Sendable (URL) -> Bool = {
            FileManager.default.isExecutableFile(atPath: $0.path)
        },
        execute: @escaping Executor = { url, arguments, timeout in
            try DeskCLIRunner.runProcess(executableURL: url, arguments: arguments, timeout: timeout)
        },
        launchITerm: @escaping ITermLauncher = {
            await DeskCLIRunner.ensureITermRunning()
        }
    ) {
        self.fixedExecutableURL = executableURL
        self.fileExists = fileExists
        self.execute = execute
        self.launchITerm = launchITerm
    }

    /// 找到可执行的海印 `desk-cli`（软链或 `海印.app` 内置）时返回 `true`。
    var isAvailable: Bool {
        fileExists(executableURL)
    }

    /// 通过 `desk-cli start` 在海印中新开一个独立 AI 会话；
    /// 若当时 iTerm2 未运行，会自动拉起 iTerm2 并重试一次；开好后自动把新分屏切到前台。
    func startSession(
        agent: AgentID,
        projectPath: String,
        displayName: String,
        openingTask: String,
        focusAfterStart: Bool = true,
        timeout: TimeInterval = 30
    ) async -> DeskStartEvaluation {
        guard isAvailable else {
            return DeskStartEvaluation(
                succeeded: false,
                message: L10n.text("未找到海印命令行工具（desk-cli）。")
            )
        }
        let arguments = DeskCLIBridge.startArguments(
            agent: agent,
            projectPath: projectPath,
            displayName: displayName,
            openingTask: openingTask
        )
        var evaluation = await runStartOnce(arguments: arguments, timeout: timeout)
        if !evaluation.succeeded, evaluation.iTermNotRunning {
            let launched = await launchITerm()
            if launched {
                evaluation = await runStartOnce(arguments: arguments, timeout: timeout)
            }
        }
        if evaluation.succeeded, focusAfterStart, let targetID = evaluation.result?.id, !targetID.isEmpty {
            await focus(target: targetID, timeout: 10)
        }
        return evaluation
    }

    /// 切到海印管理的指定分屏并把 iTerm2 提到前台（尽力而为，不阻断主流程）。
    func focus(target: String, timeout: TimeInterval = 10) async {
        guard isAvailable, !target.isEmpty else { return }
        let executable = executableURL
        let executor = execute
        _ = await Task.detached(priority: .utility) {
            try? executor(executable, DeskCLIBridge.focusArguments(target: target), timeout)
        }.value
    }

    // MARK: - 内部实现

    private func runStartOnce(arguments: [String], timeout: TimeInterval) async -> DeskStartEvaluation {
        let executable = executableURL
        let executor = execute
        return await Task.detached(priority: .userInitiated) {
            do {
                let output = try executor(executable, arguments, timeout)
                return DeskCLIBridge.evaluateStartResult(
                    exitCode: output.exitCode,
                    stdout: output.stdout,
                    stderr: output.stderr
                )
            } catch {
                return DeskStartEvaluation(
                    succeeded: false,
                    message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                )
            }
        }.value
    }

    /// 若本机装了 iTerm2 且尚未运行，主动启动并等待其进入可接收 AppleScript 的状态。
    private static func ensureITermRunning() async -> Bool {
        let bundleID = "com.googlecode.iterm2"
        let alreadyRunning = await MainActor.run {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        }
        if alreadyRunning { return true }

        guard let appURL = await MainActor.run(body: {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        }) else {
            return false
        }

        let opened: Bool = await MainActor.run {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return true
        }
        guard opened else { return false }

        // 最多等 4 秒，等 iTerm2 进程起来并完成初始化
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            let running = await MainActor.run {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .contains(where: { $0.isFinishedLaunching })
            }
            if running {
                try? await Task.sleep(nanoseconds: 500_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }

    private enum RunnerError: LocalizedError {
        case timedOut(TimeInterval)

        var errorDescription: String? {
            switch self {
            case .timedOut(let seconds):
                return L10n.format("调用海印（desk-cli）超时（%d 秒）。", Int(seconds))
            }
        }
    }

    static func runProcess(
        executableURL: URL,
        arguments: [String],
        timeout: TimeInterval
    ) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        try process.run()

        let lock = NSLock()
        var timedOut = false
        let pid = process.processIdentifier
        let timeoutWork = DispatchWorkItem {
            guard process.isRunning else { return }
            lock.lock()
            timedOut = true
            lock.unlock()
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                if process.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

        let group = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.wait()
        process.waitUntilExit()
        timeoutWork.cancel()

        lock.lock()
        let didTimeOut = timedOut
        lock.unlock()
        if didTimeOut {
            throw RunnerError.timedOut(timeout)
        }

        return ProcessOutput(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        )
    }
}
