import Foundation

/// A throwaway `UserDefaults` for `--snapshot` and tests, kept out of the real preferences.
///
/// A named suite lives in `~/Library/Preferences/<name>.plist`, and `removePersistentDomain`
/// clears its keys but leaves the file, so each run used to leave one there. A suite name that is
/// an absolute path is stored at `<path>.plist` instead, so this one lives in its own temporary
/// folder and `discard()` removes the folder.
public final class ScratchDefaults: @unchecked Sendable {
    public let defaults: UserDefaults
    /// Absolute path, without `.plist`; also usable with `UserDefaults(suiteName:)`.
    public let suiteName: String
    private let folder: URL

    public init() {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cc-session-doctor-defaults-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suiteName = folder.appendingPathComponent("defaults").path
        defaults = UserDefaults(suiteName: suiteName)!
    }

    /// Drops the suite and deletes its folder. Safe to call more than once.
    public func discard() {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: folder)
    }

    deinit { discard() }
}
