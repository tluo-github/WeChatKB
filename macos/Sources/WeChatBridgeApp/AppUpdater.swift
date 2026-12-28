// AppUpdater.swift
// 注意：本文件是微信流中唯一允许联网的模块。
// 仅在用户手动点击「检查更新…」时触发，绝不在启动时或后台自动联网；
// 所有网络请求及每一跳重定向仅允许 HTTPS 访问在音闻官网（zaiyinwen.com）。
// 网络策略：默认直连 zaiyinwen.com；仅在直连发生网络错误或超时时，回退使用系统代理重试一次。

import AppKit
import CryptoKit
import Foundation
import WeChatBridgeCore

/// 微信流手动更新器：检查在音闻官网清单 → 按芯片下载 DMG → 校验 SHA-256 / 签名 / 团队 ID / Apple 公证 → 独立脚本替换并重启。
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    // MARK: - 常量

    /// 发行签名证书（Developer ID Application: Tao Luo）的团队 ID
    nonisolated static let expectedTeamID = "MZ9KV92QM2"

    /// 在音闻官网在线更新清单与安装包根地址
    nonisolated static let updateBaseURL = URL(
        string: "https://zaiyinwen.com/updates/wechatkb/"
    )!

    /// 更新包所在的 OSS 域名与路径前缀（下载流量不走网站；清单和下载页仍在 zaiyinwen.com）
    nonisolated static let packageHost = "zaiyinwen.oss-cn-shanghai.aliyuncs.com"
    nonisolated static let packagePathPrefix = "/software/wechatkb/"

    /// 在音闻官网微信流下载页默认地址
    nonisolated static let defaultDownloadPageURL = URL(
        string: "https://zaiyinwen.com/apps/wechatkb/"
    )!

    /// 清单与下载页只允许访问的主机
    nonisolated static let websiteHost = "zaiyinwen.com"

    /// DMG 内的应用包名与默认目标安装路径
    nonisolated static let appBundleName = "微信流.app"
    nonisolated static let defaultTargetAppPath = "/Applications/微信流.app"

    /// 检查接口超时（秒）
    nonisolated static let checkTimeoutSeconds: TimeInterval = 20

    // MARK: - 数据模型

    /// 在音闻官网在线更新清单（对应 darwin-arm64.json / darwin-x86_64.json）
    struct UpdateManifest: Decodable, Equatable, Sendable {
        let version: String
        let build: Int?
        let notes: String?
        let pubDate: String?
        let url: URL
        let sha256: String
        let size: Int64?
        let downloadPage: URL?

        enum CodingKeys: String, CodingKey {
            case version
            case build
            case notes
            case pubDate = "pub_date"
            case url
            case sha256
            case size
            case downloadPage = "download_page"
        }

        init(
            version: String,
            build: Int? = nil,
            notes: String? = nil,
            pubDate: String? = nil,
            url: URL,
            sha256: String,
            size: Int64? = nil,
            downloadPage: URL? = nil
        ) {
            self.version = version
            self.build = build
            self.notes = notes
            self.pubDate = pubDate
            self.url = url
            self.sha256 = sha256
            self.size = size
            self.downloadPage = downloadPage
        }
    }

    enum Phase: Equatable {
        case idle
        case checking
        case downloading(progress: Double?)
        case verifying(step: String)
        case preparingRestart
        case upToDate(version: String)
        case failed(message: String)
    }

    enum UpdateError: LocalizedError, Equatable {
        case disallowedHost(String)
        case unsupportedArchitecture(String)
        case timedOut
        case networkUnavailable(detail: String)
        case manifestNotFound
        case assetNotFound(fileName: String)
        case httpStatus(code: Int)
        case invalidResponse
        case invalidManifest(String)
        case sha256Mismatch(expected: String, actual: String)
        case mountFailed(String)
        case appNotFoundInDMG
        case codesignVerifyFailed(String)
        case teamIDMismatch(expected: String, actual: String?)
        case notarizationFailed(String)
        case copyFailed(String)
        case applicationsNotWritable
        case scriptLaunchFailed(String)

        var errorDescription: String? {
            switch self {
            case .disallowedHost(let host):
                return L10n.format("已拦截非在音闻官网（zaiyinwen.com）域名请求：%@", host)
            case .unsupportedArchitecture(let arch):
                return L10n.format("当前芯片架构（%@）暂不支持在线更新，请前往在音闻官网（zaiyinwen.com）手动下载。", arch)
            case .timedOut:
                return L10n.text("连接在音闻官网（zaiyinwen.com）超时（20 秒），请稍后再试。")
            case .networkUnavailable(let detail):
                if detail.isEmpty {
                    return L10n.text("无法连接在音闻官网（zaiyinwen.com），请检查网络连接。")
                }
                return L10n.format("无法连接在音闻官网（zaiyinwen.com）：%@", detail)
            case .manifestNotFound:
                return L10n.text("在音闻官网（zaiyinwen.com）暂未找到当前平台的更新清单。")
            case .assetNotFound(let fileName):
                return L10n.format("在音闻官网（zaiyinwen.com）找不到安装包 %@。", fileName)
            case .httpStatus(let code):
                return L10n.format("在音闻官网（zaiyinwen.com）返回异常状态（HTTP %d）。", code)
            case .invalidResponse:
                return L10n.text("无法解析在音闻官网（zaiyinwen.com）返回的响应。")
            case .invalidManifest(let detail):
                return L10n.format("在音闻官网（zaiyinwen.com）更新清单校验未通过：%@", detail)
            case .sha256Mismatch:
                return L10n.text("安装包 SHA-256 校验未通过，文件可能损坏或被篡改，已中止更新。")
            case .mountFailed(let detail):
                return L10n.format("挂载 dmg 安装包失败：%@", detail)
            case .appNotFoundInDMG:
                return L10n.text("dmg 安装包中未找到「微信流.app」，已中止更新。")
            case .codesignVerifyFailed(let detail):
                return L10n.format("应用代码签名校验未通过：%@", detail)
            case .teamIDMismatch(let expected, let actual):
                return L10n.format("签名团队 ID 不匹配（期望 %@，实际 %@），已中止更新。", expected, actual ?? L10n.text("无"))
            case .notarizationFailed(let detail):
                return L10n.format("应用未通过 Apple 公证检查：%@", detail)
            case .copyFailed(let detail):
                return L10n.format("复制新版本到临时目录失败：%@", detail)
            case .applicationsNotWritable:
                return L10n.text("当前账号无权写入目标安装目录，请前往官网手动安装。")
            case .scriptLaunchFailed(let detail):
                return L10n.format("启动更新替换脚本失败：%@", detail)
            }
        }
    }

    // MARK: - 可观察状态

    @Published private(set) var phase: Phase = .idle

    /// 打开「关于」页的回调（用于在用户点击下载安装时展示实时进度）
    var showAboutPane: (() -> Void)?

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .verifying, .preparingRestart:
            return true
        case .idle, .upToDate, .failed:
            return false
        }
    }

    var statusText: String? {
        switch phase {
        case .idle:
            return nil
        case .checking:
            return L10n.text("正在检查更新…")
        case .downloading(let progress):
            if let progress {
                let pct = max(0, min(100, Int((progress * 100).rounded())))
                return L10n.format("正在下载 %d%%", pct)
            }
            return L10n.text("正在下载安装包…")
        case .verifying(let step):
            return step
        case .preparingRestart:
            return L10n.text("正在准备替换并重启…")
        case .upToDate(let version):
            return L10n.format("已是最新版 %@", version)
        case .failed(let message):
            return message
        }
    }

    private init() {}

    // MARK: - 公开流程

    /// 手动检查更新（由关于页、通用页、菜单栏或 App 菜单触发）
    func check() async {
        guard !isBusy else {
            showAboutPane?()
            return
        }
        phase = .checking

        do {
            let arch = Self.currentArchitecture()
            guard let manifestURL = Self.manifestURL(for: arch) else {
                throw UpdateError.unsupportedArchitecture(arch)
            }

            let data = try await fetchData(
                from: manifestURL,
                timeout: Self.checkTimeoutSeconds
            )
            let manifest = try Self.parseManifest(from: data)
            let latest = Self.normalizedVersion(manifest.version)
            let current = currentAppVersion()
            let cmp = Self.compareVersions(current, latest)

            switch cmp {
            case .orderedSame, .orderedDescending:
                phase = .upToDate(version: current)
                presentUpToDateAlert(currentVersion: current, latestVersion: latest)
            case .orderedAscending:
                phase = .idle
                let downloadPage = Self.resolvedDownloadPageURL(for: manifest)
                let choice = presentUpdateAvailableAlert(
                    currentVersion: current,
                    latestVersion: latest,
                    notes: manifest.notes,
                    downloadPageURL: downloadPage
                )
                switch choice {
                case .install:
                    showAboutPane?()
                    await downloadAndInstall(manifest: manifest)
                case .openDownloadPage:
                    NSWorkspace.shared.open(downloadPage)
                case .cancel:
                    break
                }
            }
        } catch {
            let message = (error as? UpdateError)?.localizedDescription ?? error.localizedDescription
            phase = .failed(message: message)
            presentErrorAlert(title: L10n.text("检查更新失败"), message: message)
        }
    }

    /// 下载安装包、校验 SHA-256 / 签名 / 团队 ID / 公证，全部通过后由独立脚本替换并重启
    func downloadAndInstall(manifest: UpdateManifest) async {
        guard !isBusy else { return }

        do {
            try Self.validateManifest(manifest)
        } catch let err as UpdateError {
            failAndAlert(title: L10n.text("无法下载更新"), error: err)
            return
        } catch {
            let msg = error.localizedDescription
            phase = .failed(message: msg)
            presentErrorAlert(title: L10n.text("无法下载更新"), message: msg)
            return
        }

        let targetPath = Self.resolvedTargetAppPath(bundleURL: Bundle.main.bundleURL)
        let targetParent = URL(fileURLWithPath: targetPath).deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: targetParent) else {
            failAndAlert(title: L10n.text("无法安装更新"), error: UpdateError.applicationsNotWritable)
            return
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wechatkb-update-\(UUID().uuidString)", isDirectory: true)
        var keepWorkDirForScript = false
        defer {
            if !keepWorkDirForScript {
                try? FileManager.default.removeItem(at: workDir)
            }
        }

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            let fileName = manifest.url.lastPathComponent.isEmpty
                ? "wechatkb-update.dmg"
                : manifest.url.lastPathComponent

            // 1. 下载对应芯片的 dmg，实时汇报下载进度
            let dmgURL = workDir.appendingPathComponent(fileName)
            phase = .downloading(progress: 0)
            try await downloadFile(from: manifest.url, fileName: fileName, to: dmgURL) { [weak self] written, total in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if total > 0 {
                        self.phase = .downloading(progress: Double(written) / Double(total))
                    } else {
                        self.phase = .downloading(progress: nil)
                    }
                }
            }

            // 2. 校验 SHA-256（CryptoKit）
            phase = .verifying(step: L10n.text("正在校验文件完整性…"))
            let actualHash = try await Task.detached(priority: .userInitiated) {
                try Self.sha256Hex(ofFileAt: dmgURL)
            }.value
            guard actualHash == manifest.sha256 else {
                throw UpdateError.sha256Mismatch(expected: manifest.sha256, actual: actualHash)
            }

            // 3. 挂载 dmg → 校验签名 / 团队 ID / 公证 → ditto 拷到临时目录 → 卸载 dmg
            let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
            let stagedDir = workDir.appendingPathComponent("staged", isDirectory: true)
            let stagedApp = stagedDir.appendingPathComponent(Self.appBundleName, isDirectory: true)
            try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)

            phase = .verifying(step: L10n.text("正在挂载安装包…"))
            try await Self.verifyAndStageFromDMG(
                dmgURL: dmgURL,
                mountDir: mountDir,
                stagedAppURL: stagedApp,
                onStep: { [weak self] step in
                    Task { @MainActor [weak self] in
                        self?.phase = .verifying(step: step)
                    }
                }
            )

            // 4. 启动与当前进程脱钩的替换脚本，随后退出自身
            phase = .preparingRestart
            try Self.launchReplaceScript(
                stagedAppURL: stagedApp,
                targetAppPath: targetPath,
                workDir: workDir
            )
            keepWorkDirForScript = true
            NSApp.terminate(nil)
        } catch {
            let message = (error as? UpdateError)?.localizedDescription ?? error.localizedDescription
            phase = .failed(message: message)
            presentErrorAlert(title: L10n.text("更新失败"), message: message)
        }
    }

    // MARK: - 纯函数（可单测）

    /// 当前本机芯片架构（`arm64` 或 `x86_64`）
    nonisolated static func currentArchitecture() -> String {
        #if arch(arm64)
            return "arm64"
        #elseif arch(x86_64)
            return "x86_64"
        #else
            var info = utsname()
            uname(&info)
            let machine = withUnsafePointer(to: &info.machine) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
            }
            return machine
        #endif
    }

    /// 解析目标替换路径：若当前运行包本身是位于 `/Applications/` 下的 `.app` 则原地替换，否则使用 `/Applications/微信流.app`
    nonisolated static func resolvedTargetAppPath(bundleURL: URL) -> String {
        let path = bundleURL.standardizedFileURL.path
        if path.hasPrefix("/Applications/"), path.hasSuffix(".app") {
            return path
        }
        return defaultTargetAppPath
    }

    /// 按芯片架构拼装在音闻官网清单地址（`darwin-arm64.json` 或 `darwin-x86_64.json`）
    nonisolated static func manifestURL(for arch: String) -> URL? {
        let normArch = normalizedArchitecture(arch)
        switch normArch {
        case "arm64":
            return updateBaseURL.appendingPathComponent("darwin-arm64.json")
        case "x86_64":
            return updateBaseURL.appendingPathComponent("darwin-x86_64.json")
        default:
            return nil
        }
    }

    /// 清单、下载页地址：仅 HTTPS 且主机严格为 zaiyinwen.com
    nonisolated static func isAllowedURL(_ url: URL) -> Bool {
        isSecureURL(url, host: websiteHost)
    }

    nonisolated private static func isSecureURL(_ url: URL, host allowed: String) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443
        else { return false }
        return host == allowed
    }

    /// 校验更新包 URL（含下载时的每一跳）：必须是 HTTPS 的 OSS 域名，且路径位于 `/software/wechatkb/` 下且非目录、无路径穿越、无查询串
    nonisolated static func isAllowedUpdateAssetURL(_ url: URL) -> Bool {
        guard isSecureURL(url, host: packageHost), url.query == nil else { return false }
        let rawPath = url.path
        guard rawPath.hasPrefix(packagePathPrefix),
              rawPath.count > packagePathPrefix.count,
              !rawPath.hasSuffix("/"),
              !url.pathComponents.contains("..")
        else { return false }
        let standardizedPath = url.standardized.path
        return standardizedPath.hasPrefix(packagePathPrefix)
            && standardizedPath.count > packagePathPrefix.count
    }

    /// 校验 SHA-256 是否为 64 位小写十六进制字符串
    nonisolated static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 97 && b <= 102)
        }
    }

    /// 解码并强校验在音闻官网更新清单 JSON
    nonisolated static func parseManifest(from data: Data) throws -> UpdateManifest {
        let manifest: UpdateManifest
        do {
            manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
        } catch {
            throw UpdateError.invalidManifest(L10n.text("清单格式错误或缺少必填字段。"))
        }
        try validateManifest(manifest)
        return manifest
    }

    /// 对已解码的更新清单执行强校验
    nonisolated static func validateManifest(_ manifest: UpdateManifest) throws {
        let ver = normalizedVersion(manifest.version)
        guard !ver.isEmpty else {
            throw UpdateError.invalidManifest(L10n.text("版本号为空。"))
        }
        guard isSecureURL(manifest.url, host: packageHost) else {
            throw UpdateError.disallowedHost(manifest.url.host ?? manifest.url.absoluteString)
        }
        guard isAllowedUpdateAssetURL(manifest.url) else {
            throw UpdateError.invalidManifest(L10n.format("安装包路径必须位于 %@ 下。", packagePathPrefix))
        }
        guard isValidSHA256Hex(manifest.sha256) else {
            throw UpdateError.invalidManifest(L10n.text("sha256 必须为 64 位小写十六进制字符串。"))
        }
        if let page = manifest.downloadPage, !isAllowedURL(page) {
            throw UpdateError.disallowedHost(page.host ?? page.absoluteString)
        }
    }

    /// 解析弹窗里「打开下载页」的目标链接（仅允许 zaiyinwen.com，否则回落官网默认下载页）
    nonisolated static func resolvedDownloadPageURL(for manifest: UpdateManifest) -> URL {
        if let page = manifest.downloadPage, isAllowedURL(page) {
            return page
        }
        return defaultDownloadPageURL
    }

    /// 规范化版本号（去首尾空白与开头的 v / V）
    nonisolated static func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    nonisolated private static func normalizedArchitecture(_ arch: String) -> String {
        let rawArch = arch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch rawArch {
        case "aarch64": return "arm64"
        case "amd64": return "x86_64"
        default: return rawArch
        }
    }

    /// 语义版本比较：支持 `v` 前缀、任意段数（如 `1.2` 与 `1.2.0` 相等、`1.1.1` < `1.10.0`）以及预发布后缀
    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = parseSemVer(lhs)
        let b = parseSemVer(rhs)

        let count = max(a.core.count, b.core.count)
        for i in 0..<count {
            let va = i < a.core.count ? a.core[i] : 0
            let vb = i < b.core.count ? b.core[i] : 0
            if va < vb { return .orderedAscending }
            if va > vb { return .orderedDescending }
        }

        switch (a.prerelease, b.prerelease) {
        case (nil, nil):
            return .orderedSame
        case (.some, nil):
            return .orderedAscending
        case (nil, .some):
            return .orderedDescending
        case (.some(let pa), .some(let pb)):
            let segsA = pa.split(separator: ".").map(String.init)
            let segsB = pb.split(separator: ".").map(String.init)
            let n = max(segsA.count, segsB.count)
            for i in 0..<n {
                if i >= segsA.count { return .orderedAscending }
                if i >= segsB.count { return .orderedDescending }
                let sa = segsA[i]
                let sb = segsB[i]
                if let na = Int(sa), let nb = Int(sb) {
                    if na != nb { return na < nb ? .orderedAscending : .orderedDescending }
                } else if sa != sb {
                    return sa < sb ? .orderedAscending : .orderedDescending
                }
            }
            return .orderedSame
        }
    }

    /// 从 `codesign -dv` 输出中提取 `TeamIdentifier=` 的值
    nonisolated static func parseTeamIdentifier(from codesignOutput: String) -> String? {
        for rawLine in codesignOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && value != "not set" {
                    return value
                }
            }
        }
        return nil
    }

    /// 截断更新说明正文到指定字符数（默认 800 字）
    nonisolated static func truncatedReleaseBody(_ body: String?, maxLength: Int = 800) -> String {
        let trimmed = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L10n.text("本次发布未提供更新说明。") }
        guard trimmed.count > maxLength else { return trimmed }
        let end = trimmed.index(trimmed.startIndex, offsetBy: maxLength)
        return String(trimmed[..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// 流式计算文件 SHA-256（小写十六进制），避免把大 dmg 一次性读入内存
    nonisolated static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 网络请求（默认直连，直连网络失败时自动回退系统代理重试一次）

    nonisolated static func directSessionConfiguration(
        requestTimeout: TimeInterval = AppUpdater.checkTimeoutSeconds,
        resourceTimeout: TimeInterval? = nil
    ) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout ?? requestTimeout
        cfg.waitsForConnectivity = false
        return cfg
    }

    nonisolated static func systemProxySessionConfiguration(
        requestTimeout: TimeInterval = AppUpdater.checkTimeoutSeconds,
        resourceTimeout: TimeInterval? = nil
    ) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout ?? requestTimeout
        cfg.waitsForConnectivity = false
        return cfg
    }

    nonisolated static func shouldRetryWithSystemProxy(_ error: UpdateError) -> Bool {
        switch error {
        case .timedOut, .networkUnavailable:
            return true
        default:
            return false
        }
    }

    private func fetchData(
        from url: URL,
        timeout: TimeInterval,
        notFoundFileName: String? = nil
    ) async throws -> Data {
        guard Self.isAllowedURL(url) else {
            throw UpdateError.disallowedHost(url.host ?? url.absoluteString)
        }

        let directConfig = Self.directSessionConfiguration(requestTimeout: timeout)
        let proxyConfig = Self.systemProxySessionConfiguration(requestTimeout: timeout)
        do {
            return try await performDataRequest(
                url: url,
                config: directConfig,
                timeout: timeout,
                notFoundFileName: notFoundFileName
            )
        } catch let firstErr as UpdateError where Self.shouldRetryWithSystemProxy(firstErr) {
            return try await performDataRequest(
                url: url,
                config: proxyConfig,
                timeout: timeout,
                notFoundFileName: notFoundFileName
            )
        }
    }

    private func performDataRequest(
        url: URL,
        config: URLSessionConfiguration,
        timeout: TimeInterval,
        notFoundFileName: String?
    ) async throws -> Data {
        let guardDelegate = UpdateRedirectGuard()
        let session = URLSession(configuration: config, delegate: guardDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("WeChatKB/\(currentAppVersion())", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: req)
            if let blockedHost = guardDelegate.blockedHost {
                throw UpdateError.disallowedHost(blockedHost)
            }
            try Self.validateHTTPResponse(response, notFoundFileName: notFoundFileName)
            return data
        } catch let err as UpdateError {
            throw err
        } catch {
            if let blockedHost = guardDelegate.blockedHost {
                throw UpdateError.disallowedHost(blockedHost)
            }
            throw Self.mapNetworkError(error)
        }
    }

    private func downloadFile(
        from url: URL,
        fileName: String,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard Self.isAllowedUpdateAssetURL(url) else {
            throw UpdateError.disallowedHost(url.host ?? url.absoluteString)
        }

        let directConfig = Self.directSessionConfiguration(
            requestTimeout: Self.checkTimeoutSeconds,
            resourceTimeout: 600
        )
        let proxyConfig = Self.systemProxySessionConfiguration(
            requestTimeout: Self.checkTimeoutSeconds,
            resourceTimeout: 600
        )
        do {
            try await performDownload(
                url: url,
                fileName: fileName,
                destinationURL: destinationURL,
                config: directConfig,
                onProgress: onProgress
            )
        } catch let firstErr as UpdateError where Self.shouldRetryWithSystemProxy(firstErr) {
            try? FileManager.default.removeItem(at: destinationURL)
            try await performDownload(
                url: url,
                fileName: fileName,
                destinationURL: destinationURL,
                config: proxyConfig,
                onProgress: onProgress
            )
        }
    }

    private func performDownload(
        url: URL,
        fileName: String,
        destinationURL: URL,
        config: URLSessionConfiguration,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let delegate = UpdateDownloadDelegate(
            fileName: fileName,
            destinationURL: destinationURL,
            onProgress: onProgress
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.checkTimeoutSeconds)
        req.setValue("WeChatKB/\(currentAppVersion())", forHTTPHeaderField: "User-Agent")

        try await delegate.start(request: req, on: session)
    }

    nonisolated private static func validateHTTPResponse(
        _ response: URLResponse,
        notFoundFileName: String? = nil
    ) throws {
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        if (200...299).contains(http.statusCode) { return }
        if http.statusCode == 404 {
            if let notFoundFileName {
                throw UpdateError.assetNotFound(fileName: notFoundFileName)
            }
            throw UpdateError.manifestNotFound
        }
        throw UpdateError.httpStatus(code: http.statusCode)
    }

    nonisolated private static func mapNetworkError(_ error: Error) -> UpdateError {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            switch nsErr.code {
            case NSURLErrorTimedOut:
                return .timedOut
            case NSURLErrorNotConnectedToInternet,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotFindHost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed:
                return .networkUnavailable(detail: "")
            default:
                return .networkUnavailable(detail: nsErr.localizedDescription)
            }
        }
        return .networkUnavailable(detail: error.localizedDescription)
    }

    // MARK: - 挂载、校验与替换脚本

    nonisolated private static func verifyAndStageFromDMG(
        dmgURL: URL,
        mountDir: URL,
        stagedAppURL: URL,
        onStep: @escaping @Sendable (String) -> Void
    ) async throws {
        let verifySignText = L10n.text("正在校验应用签名…")
        let verifyTeamText = L10n.text("正在核对签名团队 ID…")
        let verifyNotaryText = L10n.text("正在校验 Apple 公证…")
        let unpackText = L10n.text("正在解压新版本…")

        try await Task.detached(priority: .userInitiated) {
            let attach = try runProcess(
                "/usr/bin/hdiutil",
                arguments: ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, dmgURL.path]
            )
            guard attach.exitCode == 0 else {
                throw UpdateError.mountFailed(attach.combinedOutput)
            }
            defer {
                let detach = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet"])
                if detach?.exitCode != 0 {
                    _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force", "-quiet"])
                }
            }

            let mountedApp = mountDir.appendingPathComponent(appBundleName, isDirectory: true)
            guard FileManager.default.fileExists(atPath: mountedApp.path) else {
                throw UpdateError.appNotFoundInDMG
            }

            // 校验 1：codesign --verify --deep --strict
            onStep(verifySignText)
            let verifySign = try runProcess(
                "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", mountedApp.path]
            )
            guard verifySign.exitCode == 0 else {
                throw UpdateError.codesignVerifyFailed(verifySign.combinedOutput)
            }

            // 校验 2：codesign -dv 检查 TeamIdentifier
            onStep(verifyTeamText)
            let inspectSign = try runProcess(
                "/usr/bin/codesign",
                arguments: ["-dv", mountedApp.path]
            )
            let teamID = parseTeamIdentifier(from: inspectSign.combinedOutput)
            guard inspectSign.exitCode == 0, teamID == expectedTeamID else {
                throw UpdateError.teamIDMismatch(expected: expectedTeamID, actual: teamID)
            }

            // 校验 3：spctl --assess --type execute 检查公证
            onStep(verifyNotaryText)
            let spctl = try runProcess(
                "/usr/sbin/spctl",
                arguments: ["--assess", "--type", "execute", mountedApp.path]
            )
            guard spctl.exitCode == 0 else {
                throw UpdateError.notarizationFailed(spctl.combinedOutput)
            }

            // 拷贝到临时目录（卸载 dmg 由 defer 完成）
            onStep(unpackText)
            let ditto = try runProcess(
                "/usr/bin/ditto",
                arguments: [mountedApp.path, stagedAppURL.path]
            )
            guard ditto.exitCode == 0 else {
                throw UpdateError.copyFailed(ditto.combinedOutput)
            }
        }.value
    }

    /// 生成独立的 /bin/sh 替换脚本：等旧进程退出 → 备份旧 App → ditto 写入新 App → 失败自动回滚 → 重建注册并重启新 App
    nonisolated static func makeReplaceScript() -> String {
        """
        #!/bin/sh
        set -u

        OLD_PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        WORK_DIR="$4"
        BACKUP_DIR="$WORK_DIR/backup"
        BACKUP_APP="$BACKUP_DIR/微信流.app"
        LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

        # 1. 等待旧 App 退出（最多 60 秒；若用户取消退出则清理临时目录并中止）
        WAITED=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
          if [ "$WAITED" -ge 300 ]; then
            rm -rf "$WORK_DIR"
            exit 0
          fi
          sleep 0.2
          WAITED=$((WAITED + 1))
        done

        # 2. 备份现有目标 App
        HAS_BACKUP=0
        if [ -e "$TARGET_APP" ]; then
          mkdir -p "$BACKUP_DIR"
          if mv "$TARGET_APP" "$BACKUP_APP"; then
            HAS_BACKUP=1
          else
            rm -rf "$WORK_DIR"
            exit 1
          fi
        fi

        # 3. 放入新 App（成功删备份，失败恢复备份）
        if /usr/bin/ditto "$STAGED_APP" "$TARGET_APP"; then
          [ "$HAS_BACKUP" -eq 1 ] && rm -rf "$BACKUP_APP"
          /usr/bin/touch "$TARGET_APP" 2>/dev/null || true
          if [ -x "$LSREGISTER" ]; then
            "$LSREGISTER" -f "$TARGET_APP" >/dev/null 2>&1 || true
          fi
          /usr/bin/open "$TARGET_APP" >/dev/null 2>&1 || true
          rm -rf "$WORK_DIR"
          exit 0
        else
          rm -rf "$TARGET_APP"
          if [ "$HAS_BACKUP" -eq 1 ] && [ -e "$BACKUP_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP" || true
            /usr/bin/open "$TARGET_APP" >/dev/null 2>&1 || true
          fi
          rm -rf "$WORK_DIR"
          exit 1
        fi
        """
    }

    nonisolated private static func launchReplaceScript(
        stagedAppURL: URL,
        targetAppPath: String,
        workDir: URL
    ) throws {
        let scriptURL = workDir.appendingPathComponent("apply-update.sh")
        do {
            try makeReplaceScript().write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            throw UpdateError.scriptLaunchFailed(error.localizedDescription)
        }

        // 通过 nohup + 后台启动，使替换脚本与当前 App 进程彻底脱钩
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [
            "-c",
            "nohup /bin/sh \"$1\" \"$2\" \"$3\" \"$4\" \"$5\" >/dev/null 2>&1 </dev/null &",
            "_",
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            stagedAppURL.path,
            targetAppPath,
            workDir.path,
        ]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice

        do {
            try launcher.run()
            launcher.waitUntilExit()
            if launcher.terminationStatus != 0 {
                throw UpdateError.scriptLaunchFailed(L10n.format("退出码 %d", Int(launcher.terminationStatus)))
            }
        } catch let err as UpdateError {
            throw err
        } catch {
            throw UpdateError.scriptLaunchFailed(error.localizedDescription)
        }
    }

    // MARK: - 弹窗与辅助

    private enum UpdateAlertChoice {
        case install
        case openDownloadPage
        case cancel
    }

    private func currentAppVersion() -> String {
        let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "0.0.0" : trimmed
    }

    private func failAndAlert(title: String, error: UpdateError) {
        let msg = error.localizedDescription
        phase = .failed(message: msg)
        presentErrorAlert(title: title, message: msg)
    }

    private func presentUpToDateAlert(currentVersion: String, latestVersion: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.format("已是最新版 %@", currentVersion)
        alert.informativeText = L10n.format("当前安装的微信流已是在音闻官网（zaiyinwen.com）上的最新版本（%@）。", latestVersion)
        alert.addButton(withTitle: L10n.text("好"))
        alert.runModal()
    }

    private func presentUpdateAvailableAlert(
        currentVersion: String,
        latestVersion: String,
        notes: String?,
        downloadPageURL: URL
    ) -> UpdateAlertChoice {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.format("发现新版本 %@", latestVersion)
        let formattedNotes = Self.truncatedReleaseBody(notes, maxLength: 800)
        alert.informativeText = L10n.format("当前版本：%@ → 最新版本：%@\n\n%@", currentVersion, latestVersion, formattedNotes)
        alert.accessoryView = makeDownloadPageLinkView(url: downloadPageURL)
        alert.addButton(withTitle: L10n.text("下载并安装"))
        alert.addButton(withTitle: L10n.text("取消"))
        alert.addButton(withTitle: L10n.text("打开下载页"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .install
        case .alertThirdButtonReturn:
            return .openDownloadPage
        default:
            return .cancel
        }
    }

    private func makeDownloadPageLinkView(url: URL) -> NSView {
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let prefixLabel = NSTextField(labelWithString: L10n.text("官网下载页："))
        prefixLabel.font = font
        prefixLabel.textColor = .secondaryLabelColor
        prefixLabel.lineBreakMode = .byClipping

        let linkButton = ReleaseLinkButton(url: url, font: font)

        let stack = NSStackView(views: [prefixLabel, linkButton])
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let size = stack.fittingSize
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    private func presentErrorAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.text("好"))
        alert.runModal()
    }

    // MARK: - 内部解析与子进程工具

    private struct ParsedSemVer {
        let core: [Int]
        let prerelease: String?
    }

    nonisolated private static func parseSemVer(_ raw: String) -> ParsedSemVer {
        var s = normalizedVersion(raw)
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }
        let corePart: String
        let prerelease: String?
        if let dashIdx = s.firstIndex(of: "-") {
            corePart = String(s[..<dashIdx])
            let pre = String(s[s.index(after: dashIdx)...])
            prerelease = pre.isEmpty ? nil : pre
        } else {
            corePart = s
            prerelease = nil
        }
        let nums = corePart.split(separator: ".").map { Int($0) ?? 0 }
        return ParsedSemVer(core: nums, prerelease: prerelease)
    }

    private struct ProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String

        var combinedOutput: String {
            let parts = [stdout, stderr]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.joined(separator: "\n")
        }
    }

    nonisolated private static func runProcess(_ executable: String, arguments: [String]) throws -> ProcessResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()

        let group = DispatchGroup()
        final class DataBox: @unchecked Sendable { var data = Data() }
        let outBox = DataBox()
        let errBox = DataBox()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        proc.waitUntilExit()
        group.wait()

        return ProcessResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: outBox.data, encoding: .utf8) ?? "",
            stderr: String(data: errBox.data, encoding: .utf8) ?? ""
        )
    }
}

// MARK: - 弹窗可点击链接按钮

@MainActor
private final class ReleaseLinkButton: NSButton {
    private let targetURL: URL

    init(url: URL, font: NSFont) {
        self.targetURL = url
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        attributedTitle = NSAttributedString(
            string: url.absoluteString,
            attributes: [
                .font: font,
                .foregroundColor: NSColor.linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]
        )
        target = self
        action = #selector(openURL)
        sizeToFit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func openURL() {
        NSWorkspace.shared.open(targetURL)
    }
}

// MARK: - 在音闻官网重定向守卫与带进度下载委托

private final class UpdateRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _blockedHost: String?

    var blockedHost: String? {
        lock.withLock { _blockedHost }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, AppUpdater.isAllowedURL(url) else {
            let host = request.url?.host ?? request.url?.absoluteString ?? "unknown"
            lock.withLock { _blockedHost = host }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let fileName: String
    private let destinationURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var blockedHost: String?
    private var moveError: Error?
    private var lastReportedPercent: Int = -1

    init(
        fileName: String,
        destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.fileName = fileName
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(request: URLRequest, on session: URLSession) async throws {
        try await withCheckedThrowingContinuation { cont in
            lock.withLock { self.continuation = cont }
            let task = session.downloadTask(with: request)
            task.resume()
        }
    }

    private func finish(with result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            let c = continuation
            continuation = nil
            return c
        }
        switch result {
        case .success: cont?.resume()
        case .failure(let err): cont?.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, AppUpdater.isAllowedUpdateAssetURL(url) else {
            let host = request.url?.host ?? request.url?.absoluteString ?? "unknown"
            lock.withLock { blockedHost = host }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 {
            let pct = Int((Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100).rounded())
            let shouldNotify: Bool = lock.withLock {
                guard pct != lastReportedPercent else { return false }
                lastReportedPercent = pct
                return true
            }
            if shouldNotify {
                onProgress(totalBytesWritten, totalBytesExpectedToWrite)
            }
        } else {
            onProgress(totalBytesWritten, -1)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(response.statusCode)
        {
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
        } catch {
            lock.withLock { moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (blocked, moveErr) = lock.withLock { (blockedHost, moveError) }
        if let blocked {
            finish(with: .failure(AppUpdater.UpdateError.disallowedHost(blocked)))
            return
        }
        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain, nsErr.code == NSURLErrorTimedOut {
                finish(with: .failure(AppUpdater.UpdateError.timedOut))
            } else {
                finish(with: .failure(AppUpdater.UpdateError.networkUnavailable(detail: error.localizedDescription)))
            }
            return
        }
        if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if http.statusCode == 404 {
                finish(with: .failure(AppUpdater.UpdateError.assetNotFound(fileName: fileName)))
            } else {
                finish(with: .failure(AppUpdater.UpdateError.httpStatus(code: http.statusCode)))
            }
            return
        }
        if let moveErr {
            finish(with: .failure(AppUpdater.UpdateError.copyFailed(moveErr.localizedDescription)))
            return
        }
        finish(with: .success(()))
    }
}
