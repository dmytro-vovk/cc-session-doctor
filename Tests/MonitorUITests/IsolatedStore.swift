import Foundation
import Testing
@testable import MonitorUI

/// A Store whose claude dir, projects dir and cache all point into a fresh temp location that does not
/// exist, so nothing a test triggers can scan or rewrite the real ~/.claude, ~/Projects or cache.
@MainActor func isolatedStore() -> Store {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-iso-\(UUID().uuidString)")
    return Store(claudeDir: root.appendingPathComponent("claude"), projectsDir: root.appendingPathComponent("projects"),
                 cacheURL: root.appendingPathComponent("cache.json"))
}

@Suite struct TestIsolationTests {
    /// `Store()` defaults to the real folders: tests must use `isolatedStore()` (or pass temp paths).
    @Test func noTestBuildsAStoreOnTheRealFolders() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 10)
        // A bare `Store()`, not `isolatedStore()`.
        let bare = try NSRegularExpression(pattern: "(?<![A-Za-z0-9_.`])Store" + #"\(\)"#)
        let offenders = try files.filter {
            let text = try String(contentsOf: $0, encoding: .utf8)
            return bare.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        #expect(offenders.map(\.lastPathComponent) == [])
    }
}
