import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct IgnoredSummaryTests {
    @Test func ignoredFoldersAreOneLineLargestFirst() throws {
        let d = try TempDir()
        let r = d.path("r")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        try sh(r, "git", "init", "-q", "-b", "main")
        try d.write("r/.gitignore", "build/\n*.log\n.env\n")
        try d.write("r/build/a.bin", String(repeating: "x", count: 200_000))
        try d.write("r/build/sub/b.bin", "x")
        try d.write("r/run.log", "x")
        try d.write("r/.env", "K=v")
        let s = IgnoredSummary.of(worktree: r.path)
        #expect(!s.failed)
        #expect(s.top.first?.path == "build/")
        #expect(Set(s.top.map(\.path)) == ["build/", "run.log", ".env"])
        #expect((s.top.first?.bytes ?? 0) >= 200_000)
        let one = IgnoredSummary.of(worktree: r.path, limit: 1)
        #expect(one.top.map(\.path) == ["build/"] && one.restCount == 2 && one.restBytes > 0)
    }

    @Test func notARepoIsAFailureNotEmpty() throws {
        let d = try TempDir()
        #expect(IgnoredSummary.of(worktree: d.url.path).failed)
    }

    @Test func unknownSizesSortLast() {
        let s = IgnoredSummary.summarize([.init(path: "a", bytes: nil), .init(path: "b", bytes: 5), .init(path: "c", bytes: 9)], limit: 2)
        #expect(s.top.map(\.path) == ["c", "b"] && s.restCount == 1 && s.restBytes == 0)
    }
}
