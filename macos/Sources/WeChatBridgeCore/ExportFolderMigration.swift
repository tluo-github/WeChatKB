import Foundation

/// 1.0.4 renamed the default export folder from `~/Documents/WeChatKB/` to
/// `~/Documents/微信流/`, so the folder people see matches the app's name.
///
/// An existing user's chats must follow without anything being lost, so the
/// rules are deliberately narrow:
/// - Only the default location is touched. A custom root or a custom
///   subfolder is the user's own choice and is left exactly as it is.
/// - The move is a rename on the same volume (atomic, nothing copied); the
///   old name is kept as a symbolic link, so paths already pasted into AI
///   sessions, notes or other apps still resolve.
/// - When both folders already exist, nothing is moved or merged: the user
///   keeps writing to the old one rather than having chats split in two.
/// - Any failure leaves the files where they were and keeps the old name.
public enum ExportFolderMigration {
    public static let legacySubfolder = "WeChatKB"
    public static let currentSubfolder = "微信流"

    public enum Outcome: Equatable, Sendable {
        /// Not the default location, or no legacy folder: nothing to do.
        case untouched
        /// The legacy folder was renamed and a link left in its place.
        case moved
        /// Already renamed earlier (the legacy name is a link to the new one).
        case alreadyMoved
        /// Both folders exist, or the rename failed: keep using the legacy one.
        case keptLegacy
    }

    /// Returns the subfolder the app should use from now on and what happened.
    ///
    /// - Parameters:
    ///   - storedSubfolder: the saved preference, `nil` if never saved.
    ///   - storedRoot: the saved root folder, `nil` if never saved.
    ///   - defaultRoot: `~/Documents`.
    public static func migrate(
        storedSubfolder: String?,
        storedRoot: String?,
        defaultRoot: String,
        fileManager: FileManager = .default
    ) -> (subfolder: String, outcome: Outcome) {
        let rootIsDefault = storedRoot.map { standardized($0) == standardized(defaultRoot) } ?? true
        let subfolderIsLegacyDefault = storedSubfolder == nil || storedSubfolder == legacySubfolder
        guard rootIsDefault, subfolderIsLegacyDefault else {
            return (storedSubfolder ?? currentSubfolder, .untouched)
        }

        let root = URL(fileURLWithPath: storedRoot ?? defaultRoot, isDirectory: true)
        let legacy = root.appendingPathComponent(legacySubfolder, isDirectory: true)
        let current = root.appendingPathComponent(currentSubfolder, isDirectory: true)

        if isSymbolicLink(legacy, fileManager) {
            // Ours (or a hand-made one) pointing at the new folder: switch over.
            if legacy.resolvingSymlinksInPath().standardizedFileURL.path
                == current.resolvingSymlinksInPath().standardizedFileURL.path,
               isDirectory(current, fileManager) {
                return (currentSubfolder, .alreadyMoved)
            }
            return (legacySubfolder, .keptLegacy)
        }

        guard isDirectory(legacy, fileManager) else {
            // Never exported anything to the old place: a fresh default.
            return (currentSubfolder, .untouched)
        }

        if fileManager.fileExists(atPath: current.path) || isSymbolicLink(current, fileManager) {
            return (legacySubfolder, .keptLegacy)
        }

        do {
            try fileManager.moveItem(at: legacy, to: current)
        } catch {
            return (legacySubfolder, .keptLegacy)
        }
        // A relative link keeps working if the whole Documents folder moves.
        try? fileManager.createSymbolicLink(atPath: legacy.path, withDestinationPath: currentSubfolder)
        return (currentSubfolder, .moved)
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }

    private static func isSymbolicLink(_ url: URL, _ fileManager: FileManager) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    private static func isDirectory(_ url: URL, _ fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
