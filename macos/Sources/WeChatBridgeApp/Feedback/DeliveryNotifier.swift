import AppKit
import UserNotifications
import WeChatBridgeCore

/// The registration surface lets startup wiring be checked without asking the
/// system notification service from an unbundled test runner.
protocol DeliveryNotificationCenter: AnyObject {
    var delegate: UNUserNotificationCenterDelegate? { get set }
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
}

extension UNUserNotificationCenter: DeliveryNotificationCenter {}

/// System notification for Markdown knowledge-base exports, carrying a one-tap
/// button to reveal the exported Markdown file in Finder.
@MainActor
final class DeliveryNotifier: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let folderCategoryIdentifier = "folderDelivery"
    nonisolated static let revealActionIdentifier = "revealInFinder"

    private nonisolated static let revealPathsKey = "revealPaths"

    private var isConfigured = false
    private let providedCenter: (any DeliveryNotificationCenter)?
    private var center: any DeliveryNotificationCenter {
        providedCenter ?? UNUserNotificationCenter.current()
    }

    init(center: (any DeliveryNotificationCenter)? = nil) {
        providedCenter = center
        super.init()
    }

    /// Reports a Markdown knowledge-base export; clicking reveals the `.md` file(s) in Finder.
    func notify(savedTo folderName: String, revealing notes: [URL]) async {
        await add(
            title: L10n.format("已导出 Markdown 到 %@", folderName),
            category: Self.folderCategoryIdentifier,
            userInfo: Self.userInfo(forRevealing: notes)
        )
    }

    private func add(title: String, category: String, userInfo: [AnyHashable: Any]) async {
        configure()

        let center = self.center
        guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.categoryIdentifier = category
        content.userInfo = userInfo
        try? await center.add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    nonisolated static func userInfo(forRevealing notes: [URL]) -> [AnyHashable: Any] {
        [revealPathsKey: notes.map(\.path)]
    }

    nonisolated static func revealPaths(from userInfo: [AnyHashable: Any]) -> [URL] {
        (userInfo[revealPathsKey] as? [String])?.map { URL(fileURLWithPath: $0) } ?? []
    }

    func configure() {
        guard !isConfigured else { return }
        isConfigured = true
        let center = self.center
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.folderCategoryIdentifier,
                actions: [
                    UNNotificationAction(
                        identifier: Self.revealActionIdentifier,
                        title: L10n.text("在访达中显示")
                    )
                ],
                intentIdentifiers: []
            ),
        ])
        center.delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard response.actionIdentifier == Self.revealActionIdentifier
            || response.actionIdentifier == UNNotificationDefaultActionIdentifier
        else {
            completionHandler()
            return
        }
        let userInfo = response.notification.request.content.userInfo
        Task { @MainActor in
            let notes = Self.revealPaths(from: userInfo)
            if !notes.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(notes)
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}
