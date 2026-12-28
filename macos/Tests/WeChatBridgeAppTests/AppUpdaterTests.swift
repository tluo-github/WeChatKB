import Foundation
import XCTest
@testable import WeChatBridgeApp

final class AppUpdaterTests: XCTestCase {
    private let sampleHash = "a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3"

    func testManifestURLMatchesArchitecture() {
        XCTAssertEqual(
            AppUpdater.manifestURL(for: "arm64")?.absoluteString,
            "https://zaiyinwen.com/updates/wechatkb/darwin-arm64.json"
        )
        XCTAssertEqual(
            AppUpdater.manifestURL(for: "aarch64")?.absoluteString,
            "https://zaiyinwen.com/updates/wechatkb/darwin-arm64.json"
        )
        XCTAssertEqual(
            AppUpdater.manifestURL(for: "x86_64")?.absoluteString,
            "https://zaiyinwen.com/updates/wechatkb/darwin-x86_64.json"
        )
        XCTAssertEqual(
            AppUpdater.manifestURL(for: "amd64")?.absoluteString,
            "https://zaiyinwen.com/updates/wechatkb/darwin-x86_64.json"
        )
        XCTAssertNil(AppUpdater.manifestURL(for: "riscv64"))
    }

    func testAllowedURLWhitelistAndUpdateAssetPathValidation() {
        XCTAssertTrue(AppUpdater.isAllowedURL(URL(string: "https://zaiyinwen.com/apps/wechatkb/")!))
        XCTAssertTrue(AppUpdater.isAllowedURL(URL(string: "https://zaiyinwen.com/updates/wechatkb/darwin-arm64.json")!))

        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "http://zaiyinwen.com/updates/wechatkb/darwin-arm64.json")!))
        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "https://cdn.zaiyinwen.com/updates/wechatkb/darwin-arm64.json")!))
        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "https://zaiyinwen.com.evil.com/updates/wechatkb/darwin-arm64.json")!))
        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "https://zaiyinwen.com:8443/updates/wechatkb/darwin-arm64.json")!))
        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "https://user@zaiyinwen.com/updates/wechatkb/darwin-arm64.json")!))
        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "https://github.com/tluo-github/WeChatKB")!))

        XCTAssertTrue(AppUpdater.isAllowedUpdateAssetURL(URL(string: "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-macos-arm64.dmg")!))
        XCTAssertFalse(AppUpdater.isAllowedUpdateAssetURL(URL(string: "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/")!))
        XCTAssertFalse(AppUpdater.isAllowedUpdateAssetURL(URL(string: "https://zaiyinwen.com/updates/wechatkb/wechatkb-1.2.0-macos-arm64.dmg")!))
        XCTAssertFalse(AppUpdater.isAllowedUpdateAssetURL(URL(string: "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/updates/other/wechatkb-1.2.0-macos-arm64.dmg")!))
        XCTAssertFalse(AppUpdater.isAllowedUpdateAssetURL(URL(string: "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/../haiyin/a.dmg")!))
        XCTAssertFalse(AppUpdater.isAllowedUpdateAssetURL(URL(string: "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-macos-arm64.dmg?foo=1")!))
    }

    func testParseManifestValidAndRejections() throws {
        let validJSON = """
        {
          "version": "1.2.0",
          "build": 18,
          "notes": "新增在音闻官网在线升级",
          "pub_date": "2026-12-28T04:00:00.000Z",
          "url": "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-macos-arm64.dmg",
          "sha256": "\(sampleHash)",
          "size": 12345678,
          "download_page": "https://zaiyinwen.com/apps/wechatkb/"
        }
        """
        let manifest = try AppUpdater.parseManifest(from: Data(validJSON.utf8))
        XCTAssertEqual(manifest.version, "1.2.0")
        XCTAssertEqual(manifest.build, 18)
        XCTAssertEqual(manifest.sha256, sampleHash)
        XCTAssertEqual(
            AppUpdater.resolvedDownloadPageURL(for: manifest).absoluteString,
            "https://zaiyinwen.com/apps/wechatkb/"
        )

        let badHostJSON = validJSON.replacingOccurrences(of: "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/", with: "https://evil.com/software/wechatkb/")
        XCTAssertThrowsError(try AppUpdater.parseManifest(from: Data(badHostJSON.utf8)))

        let badPathJSON = validJSON.replacingOccurrences(of: "/software/wechatkb/", with: "/download/wechatkb-update/")
        XCTAssertThrowsError(try AppUpdater.parseManifest(from: Data(badPathJSON.utf8)))

        let badShaJSON = validJSON.replacingOccurrences(of: sampleHash, with: sampleHash.uppercased())
        XCTAssertThrowsError(try AppUpdater.parseManifest(from: Data(badShaJSON.utf8)))
    }

    func testVersionComparisonAndNormalization() {
        XCTAssertEqual(AppUpdater.normalizedVersion(" v1.2.0 "), "1.2.0")
        XCTAssertEqual(AppUpdater.compareVersions("1.1.1", "1.2.0"), .orderedAscending)
        XCTAssertEqual(AppUpdater.compareVersions("1.2", "1.2.0"), .orderedSame)
        XCTAssertEqual(AppUpdater.compareVersions("1.10.0", "1.2.0"), .orderedDescending)
        XCTAssertEqual(AppUpdater.compareVersions("1.2.0-beta.1", "1.2.0"), .orderedAscending)
        XCTAssertEqual(AppUpdater.compareVersions("v1.2.0", "1.2.0"), .orderedSame)
    }

    func testParseTeamIdentifierAndSHA256Streaming() throws {
        let codesignOut = """
        Executable=/Volumes/微信流/微信流.app/Contents/MacOS/WeChatBridge
        Identifier=com.wechatkb
        TeamIdentifier=MZ9KV92QM2
        """
        XCTAssertEqual(AppUpdater.parseTeamIdentifier(from: codesignOut), "MZ9KV92QM2")
        XCTAssertNil(AppUpdater.parseTeamIdentifier(from: "TeamIdentifier=not set"))

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("wechatkb-sha-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        try Data("123".utf8).write(to: tempFile)
        XCTAssertEqual(try AppUpdater.sha256Hex(ofFileAt: tempFile), sampleHash)
    }

    func testResolvedTargetAppPathAndReplaceScript() {
        XCTAssertEqual(
            AppUpdater.resolvedTargetAppPath(bundleURL: URL(fileURLWithPath: "/Applications/微信流.app")),
            "/Applications/微信流.app"
        )
        XCTAssertEqual(
            AppUpdater.resolvedTargetAppPath(bundleURL: URL(fileURLWithPath: "/tmp/build/微信流.app")),
            "/Applications/微信流.app"
        )

        let script = AppUpdater.makeReplaceScript()
        XCTAssertTrue(script.contains("BACKUP_APP=\"$BACKUP_DIR/微信流.app\""))
        XCTAssertTrue(script.contains("/usr/bin/ditto \"$STAGED_APP\" \"$TARGET_APP\""))
        XCTAssertTrue(script.contains("lsregister"))
        XCTAssertTrue(script.contains("/usr/bin/open \"$TARGET_APP\""))
    }
}
