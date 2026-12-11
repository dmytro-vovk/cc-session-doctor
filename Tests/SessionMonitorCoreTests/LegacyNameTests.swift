import Foundation
import Testing
@testable import SessionMonitorCore

/// Carry-over from the old name (CC Session Monitor): preferences once, the cache folder by a move.
@Suite struct LegacyNameTests {
    @Test func preferencesCopyOnceWithoutOverwriting() {
        let suite = "dev.dv.ccsessiondoctor.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        d.set("health", forKey: "window.section") // already set under the new name: kept
        let old: [String: Any] = ["window.section": "projects", "popover.flagged": "hint", "NSWindow Frame x": "1 2 3 4"]
        #expect(LegacyName.migratePreferences(old: old, into: d) == 2)
        #expect(d.string(forKey: "window.section") == "health")
        #expect(d.string(forKey: "popover.flagged") == "hint")
        #expect(d.string(forKey: "NSWindow Frame x") == "1 2 3 4")
        d.removeObject(forKey: "popover.flagged")
        #expect(LegacyName.migratePreferences(old: old, into: d) == 0) // once only
        #expect(d.object(forKey: "popover.flagged") == nil)
        #expect(LegacyName.migratePreferences(old: nil, into: UserDefaults(suiteName: suite + ".empty")!) == 0)
        UserDefaults.standard.removePersistentDomain(forName: suite + ".empty")
    }

    @Test func cacheFolderMovesWhenTheNewOneIsMissing() throws {
        let t = try TempDir()
        try t.write("cc-session-monitor/transcripts-v1.plist", "old")
        #expect(LegacyName.migrateCache(in: t.url))
        #expect(try String(contentsOf: t.path("cc-session-doctor/transcripts-v1.plist"), encoding: .utf8) == "old")
        #expect(!FileManager.default.fileExists(atPath: t.path("cc-session-monitor").path))
        #expect(!LegacyName.migrateCache(in: t.url)) // nothing left to move
    }

    @Test func cacheFolderLeftAloneWhenTheNewOneExists() throws {
        let t = try TempDir()
        try t.write("cc-session-monitor/transcripts-v1.plist", "old")
        try t.write("cc-session-doctor/transcripts-v1.plist", "new")
        #expect(!LegacyName.migrateCache(in: t.url))
        #expect(try String(contentsOf: t.path("cc-session-doctor/transcripts-v1.plist"), encoding: .utf8) == "new")
        #expect(FileManager.default.fileExists(atPath: t.path("cc-session-monitor").path))
    }

    /// Read-only callers (the MCP server) read the old cache file when only it exists, and move nothing.
    @Test func readOnlyCacheURLFallsBackWithoutMoving() throws {
        let t = try TempDir()
        #expect(LegacyName.cacheURLForReading(in: t.url).path == t.path("cc-session-doctor/transcripts-v1.plist").path)
        try t.write("cc-session-monitor/transcripts-v1.plist", "old")
        #expect(LegacyName.cacheURLForReading(in: t.url).path == t.path("cc-session-monitor/transcripts-v1.plist").path)
        #expect(FileManager.default.fileExists(atPath: t.path("cc-session-monitor").path))
        try t.write("cc-session-doctor/transcripts-v1.plist", "new")
        #expect(LegacyName.cacheURLForReading(in: t.url).path == t.path("cc-session-doctor/transcripts-v1.plist").path)
    }
}
