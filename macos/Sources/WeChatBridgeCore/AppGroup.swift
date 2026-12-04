import Darwin
import Foundation

/// The one identifier the app and its share extension must agree on.
///
/// It is read from `Info.plist` rather than hard-coded so a single build-script
/// substitution can retarget both bundles at once; a mismatch between the two
/// entitlements is otherwise invisible until a share silently lands in a
/// container the app cannot see. `Scripts/check-release-config.sh` asserts that
/// all four files carry the same string.
public enum AppGroup {
    public static let infoDictionaryKey = "DKAppGroupIdentifier"
    public static let storageModeKey = "DKStorageMode"

    /// Used by `swift run`, unit tests and previews, which have no bundle.
    /// Team-prefixed because macOS provisions app groups per team, and the same
    /// literal then works for both an ad-hoc local build and a Developer ID one.
    public static let fallbackIdentifier = "MZ9KV92QM2.com.wechatkb.shared"

    public static var identifier: String {
        let declared = Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey) as? String
        guard let declared, !declared.isEmpty else { return fallbackIdentifier }
        return declared
    }

    static func localDataRoot(in applicationSupport: URL, preserving legacyItem: String) -> URL {
        let current = applicationSupport.appendingPathComponent("WeChatKB", isDirectory: true)
        let legacy = applicationSupport.appendingPathComponent("WeChatBridge", isDirectory: true)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: legacy.appendingPathComponent(legacyItem).path),
           !fileManager.fileExists(atPath: current.appendingPathComponent(legacyItem).path) {
            return legacy
        }
        return current
    }

    public enum StorageMode: String, Sendable {
        case appGroup = "app-group"
        case sharedDirectory = "shared"

        /// Unsigned local builds use a plain Application Support directory:
        /// macOS treats App Group containers as TCC-protected when the code
        /// signature has no Team ID, which makes every ad-hoc build prompt.
        public static var current: StorageMode {
            guard let raw = Bundle.main.object(forInfoDictionaryKey: storageModeKey) as? String,
                  let mode = StorageMode(rawValue: raw)
            else { return .sharedDirectory }
            return mode
        }

        /// The real account home, not the sandbox container home.
        ///
        /// On iOS there is no account home to reach, and each process gets its
        /// own container: this is only a scratch root for tests and previews.
        /// iOS bundles must declare `.appGroup`, or the app and its extension
        /// would each read a different inbox.
        public static var sharedRoot: URL {
            #if os(macOS)
            let home: URL
            if let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir {
                home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            } else {
                home = FileManager.default.homeDirectoryForCurrentUser
            }
            return AppGroup.localDataRoot(
                in: home.appendingPathComponent("Library/Application Support", isDirectory: true),
                preserving: "Inbox"
            )
            #else
            return URL.applicationSupportDirectory.appendingPathComponent("WeChatKB", isDirectory: true)
            #endif
        }
    }
}
