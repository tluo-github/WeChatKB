import WeChatBridgeCore
import Foundation
import XCTest

/// `~/Documents/WeChatKB/` → `~/Documents/微信流/`: existing chats must follow
/// the rename without a single file being lost or split across two folders.
final class ExportFolderMigrationTests: XCTestCase {
    private let fm = FileManager.default
    private var documents: URL!

    override func setUpWithError() throws {
        documents = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: documents)
    }

    private var legacy: URL { documents.appendingPathComponent("WeChatKB", isDirectory: true) }
    private var current: URL { documents.appendingPathComponent("微信流", isDirectory: true) }

    private func makeChat(in root: URL, name: String = "梅园六年级2班") throws -> URL {
        let chat = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: chat.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        let note = chat.appendingPathComponent(name + ".md")
        try Data("# \(name)\n".utf8).write(to: note)
        try Data([1, 2, 3]).write(to: chat.appendingPathComponent("attachments/photo.jpg"))
        return note
    }

    private func migrate(subfolder: String?, root: String? = nil) -> (subfolder: String, outcome: ExportFolderMigration.Outcome) {
        ExportFolderMigration.migrate(storedSubfolder: subfolder, storedRoot: root, defaultRoot: documents.path)
    }

    func testMovesTheLegacyFolderAndLeavesALinkBehind() throws {
        _ = try makeChat(in: legacy)
        let result = migrate(subfolder: "WeChatKB", root: documents.path)
        XCTAssertEqual(result.subfolder, "微信流")
        XCTAssertEqual(result.outcome, .moved)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: legacy.path), "微信流")
        XCTAssertEqual(
            try String(contentsOf: current.appendingPathComponent("梅园六年级2班/梅园六年级2班.md"), encoding: .utf8),
            "# 梅园六年级2班\n"
        )
        // An old path pasted into an AI session still opens the same file.
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("梅园六年级2班/attachments/photo.jpg").path))
    }

    func testMovesWhenThePreferenceWasNeverSaved() throws {
        _ = try makeChat(in: legacy)
        XCTAssertEqual(migrate(subfolder: nil).outcome, .moved)
    }

    func testSecondRunRecognisesTheLink() throws {
        _ = try makeChat(in: legacy)
        _ = migrate(subfolder: "WeChatKB")
        let again = migrate(subfolder: "WeChatKB")
        XCTAssertEqual(again.subfolder, "微信流")
        XCTAssertEqual(again.outcome, .alreadyMoved)
    }

    func testNewUserGetsTheNewFolderWithoutAnythingBeingCreated() {
        let result = migrate(subfolder: nil)
        XCTAssertEqual(result.subfolder, "微信流")
        XCTAssertEqual(result.outcome, .untouched)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: documents.path), [])
    }

    func testBothFoldersPresentNeverMergesOrMoves() throws {
        _ = try makeChat(in: legacy, name: "旧群")
        _ = try makeChat(in: current, name: "新群")
        let result = migrate(subfolder: "WeChatKB")
        XCTAssertEqual(result.subfolder, "WeChatKB")
        XCTAssertEqual(result.outcome, .keptLegacy)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: legacy.path), ["旧群"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: current.path), ["新群"])
    }

    func testCustomSubfolderIsLeftAlone() throws {
        _ = try makeChat(in: legacy)
        let result = migrate(subfolder: "我的笔记")
        XCTAssertEqual(result.subfolder, "我的笔记")
        XCTAssertEqual(result.outcome, .untouched)
        XCTAssertFalse(fm.fileExists(atPath: current.path))
    }

    func testCustomRootIsLeftAlone() throws {
        let vault = documents.appendingPathComponent("Vault", isDirectory: true)
        let vaultLegacy = vault.appendingPathComponent("WeChatKB", isDirectory: true)
        _ = try makeChat(in: vaultLegacy)
        let result = migrate(subfolder: "WeChatKB", root: vault.path)
        XCTAssertEqual(result.subfolder, "WeChatKB")
        XCTAssertEqual(result.outcome, .untouched)
        XCTAssertTrue(fm.fileExists(atPath: vaultLegacy.appendingPathComponent("梅园六年级2班").path))
    }

    func testALinkPointingSomewhereElseIsKept() throws {
        let elsewhere = documents.appendingPathComponent("Elsewhere", isDirectory: true)
        _ = try makeChat(in: elsewhere)
        try fm.createSymbolicLink(at: legacy, withDestinationURL: elsewhere)
        let result = migrate(subfolder: "WeChatKB")
        XCTAssertEqual(result.subfolder, "WeChatKB")
        XCTAssertEqual(result.outcome, .keptLegacy)
    }
}
