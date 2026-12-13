import WeChatBridgeCore
import Foundation
import XCTest

final class ShareActionTests: XCTestCase {
    private var temporary: TemporaryInbox!

    override func setUp() {
        super.setUp()
        temporary = TemporaryInbox()
    }

    override func tearDown() {
        temporary.tearDown()
        super.tearDown()
    }

    func testCLIAgentAndLocalActionsDeclareExpectedTargets() {
        XCTAssertEqual(ShareAction.allCases.count, 8)
        XCTAssertEqual(ShareAction.codex.targetBundleIdentifiers, ["com.googlecode.iterm2", "com.apple.Terminal", "com.openai.codex"])
        XCTAssertEqual(ShareAction.claudeCode.targetBundleIdentifiers, ["com.googlecode.iterm2", "com.apple.Terminal", "com.anthropic.claudefordesktop"])
        XCTAssertEqual(ShareAction.agy.targetBundleIdentifiers, ["com.googlecode.iterm2", "com.apple.Terminal"])
        XCTAssertNil(ShareAction.clipboard.targetBundleIdentifier)
        XCTAssertNil(ShareAction.folder.targetBundleIdentifier)
        XCTAssertNil(ShareAction.collect.targetBundleIdentifier)
        XCTAssertNil(ShareAction.custom.targetBundleIdentifier)
    }

    func testHaiyinIsItsOwnEntryAndNotACLIAgent() throws {
        XCTAssertNil(ShareAction.haiyin.targetBundleIdentifier)
        XCTAssertFalse(ShareAction.haiyin.isCLIAgent)
        XCTAssertTrue(ShareAction.haiyin.needsIntent)
        XCTAssertNil(AgentID.matching(ShareAction.haiyin))
        XCTAssertEqual(ShareAction.haiyin.bundleIdentifierSuffix, "ShareHaiyin")
        let data = try JSONEncoder().encode(ShareAction.haiyin)
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"haiyin\"")
        XCTAssertEqual(try JSONDecoder().decode(ShareAction.self, from: data), .haiyin)
    }

    func testLegacyShareActionValuesDecodeGracefully() throws {
        XCTAssertEqual(try JSONDecoder().decode(ShareAction.self, from: Data("\"claude\"".utf8)), .claudeCode)
        XCTAssertEqual(try JSONDecoder().decode(ShareAction.self, from: Data("\"obsidian\"".utf8)), .folder)
        XCTAssertEqual(try JSONDecoder().decode(ShareAction.self, from: Data("\"shelf\"".utf8)), .clipboard)
        XCTAssertEqual(try JSONDecoder().decode(ShareAction.self, from: Data("\"doubao\"".utf8)), .custom)
    }

    func testFolderActionRoundTripsThroughCodable() throws {
        let data = try JSONEncoder().encode(ShareAction.folder)
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"folder\"")
        XCTAssertEqual(try JSONDecoder().decode(ShareAction.self, from: data), .folder)

        let manifest = BatchManifest(
            batchID: UUID(),
            createdAt: Date(),
            items: [],
            action: .folder
        )
        let manifestData = try BatchManifest.encoder().encode(manifest)
        XCTAssertEqual(try BatchManifest.decoder().decode(BatchManifest.self, from: manifestData).action, .folder)
    }

    func testAnIntentIsReadableExactlyOnce() throws {
        let batchID = try commitBatch(intent: BatchIntent(action: .codex, requestedAt: Date()))

        guard case .ready(let intent) = temporary.reader.consumeIntent(forBatch: batchID) else {
            return XCTFail("expected a fresh intent")
        }
        XCTAssertEqual(intent.action, .codex)
        XCTAssertEqual(temporary.reader.consumeIntent(forBatch: batchID), .none)
    }

    func testAStaleIntentIsReportedAsExpiredRatherThanCarriedOut() throws {
        let old = Date(timeIntervalSinceNow: -BatchIntent.freshnessWindow - 60)
        let batchID = try commitBatch(intent: BatchIntent(action: .claudeCode, requestedAt: old))

        let result = temporary.reader.consumeIntent(forBatch: batchID)
        guard case .expired(let intent) = result else {
            return XCTFail("expected an expired intent, got \(result)")
        }
        XCTAssertEqual(intent.action, .claudeCode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: intentURL(batchID).path))
    }

    func testOnlyForwardsWriteAnIntent() {
        XCTAssertFalse(ShareAction.clipboard.needsIntent)
        XCTAssertFalse(ShareAction.collect.needsIntent)
        for action in [ShareAction.folder, .codex, .claudeCode, .agy, .custom] {
            XCTAssertTrue(action.needsIntent, "\(action)")
        }
    }

    func testABatchWithoutAnIntentReadsAsNoRequest() throws {
        let batchID = try commitBatch(intent: nil)
        XCTAssertEqual(temporary.reader.consumeIntent(forBatch: batchID), .none)
    }

    func testAnIntentFromANewerSchemaIsNotGuessedAt() throws {
        let batchID = try commitBatch(intent: BatchIntent(action: .codex, requestedAt: Date()))
        let url = intentURL(batchID)
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        json["schemaVersion"] = BatchIntent.currentSchemaVersion + 1
        try JSONSerialization.data(withJSONObject: json).write(to: url)

        XCTAssertEqual(temporary.reader.consumeIntent(forBatch: batchID), .none)
    }

    func testTheBatchItselfSurvivesItsIntentBeingConsumed() throws {
        let batchID = try commitBatch(intent: BatchIntent(action: .clipboard, requestedAt: Date()))
        _ = temporary.reader.consumeIntent(forBatch: batchID)
        XCTAssertEqual(temporary.reader.loadBatches().flatMap(\.items).count, 1)
    }

    private func intentURL(_ batchID: UUID) -> URL {
        temporary.inbox.ready
            .appendingPathComponent(batchID.uuidString, isDirectory: true)
            .appendingPathComponent(BatchIntent.fileName)
    }

    private func commitBatch(intent: BatchIntent?) throws -> UUID {
        let directory = try temporary.commitBatch(
            names: ["聊天记录.zip"],
            action: intent?.action ?? .clipboard,
            intent: intent
        )
        return temporary.batchID(of: directory)
    }
}
