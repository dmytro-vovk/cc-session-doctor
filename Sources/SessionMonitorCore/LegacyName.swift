import Foundation

/// One-time carry-over from the app's old name, CC Session Monitor (bundle `local.cc-session-monitor`).
public enum LegacyName {
    public static let oldDefaultsDomain = "local.cc-session-monitor"
    static let oldCacheFolder = "cc-session-monitor"
    static let newCacheFolder = "cc-session-doctor"
    static let migratedKey = "legacy.preferencesMigrated"

    /// Copies the old app's preferences into `defaults` for keys it does not have yet, once (a marker key
    /// records it, so a preference reset later is not brought back). Returns how many keys were copied.
    @discardableResult
    public static func migratePreferences(old: [String: Any]?, into defaults: UserDefaults) -> Int {
        guard let old, !defaults.bool(forKey: migratedKey) else { return 0 }
        var copied = 0
        for (k, v) in old where defaults.object(forKey: k) == nil { defaults.set(v, forKey: k); copied += 1 }
        defaults.set(true, forKey: migratedKey)
        return copied
    }

    /// Moves `<caches>/cc-session-monitor` to `<caches>/cc-session-doctor` when only the old one exists,
    /// so the transcript cache is not rebuilt. True when it moved.
    @discardableResult
    public static func migrateCache(in caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) -> Bool {
        let fm = FileManager.default
        let old = caches.appendingPathComponent(oldCacheFolder, isDirectory: true)
        let new = caches.appendingPathComponent(newCacheFolder, isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return false }
        return (try? fm.moveItem(at: old, to: new)) != nil
    }

    /// The transcript cache file to read without moving anything: the new one, else the old one when only
    /// it exists (read-only callers such as the MCP server).
    public static func cacheURLForReading(in caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) -> URL {
        let file = "transcripts-v1.plist"
        let new = caches.appendingPathComponent(newCacheFolder, isDirectory: true).appendingPathComponent(file)
        let old = caches.appendingPathComponent(oldCacheFolder, isDirectory: true).appendingPathComponent(file)
        let fm = FileManager.default
        return !fm.fileExists(atPath: new.path) && fm.fileExists(atPath: old.path) ? old : new
    }
}
