import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct ProjectScanTests {
    @Test func fullScanBuildsTheInventory() throws {
        let d = try TempDir()
        let repo = d.path("Projects/app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try sh(repo, "git", "init", "-q", "-b", "main")
        _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
        try d.writeJSONL("claude/projects/-app/S1.jsonl", [userPrompt(Date().timeIntervalSince1970 - base, cwd: repo.path)])
        try FileManager.default.createDirectory(at: d.path("claude/sessions"), withIntermediateDirectories: true)
        var o = ScanOptions(claudeDir: d.path("claude"), projectsDir: d.path("Projects"), days: 14,
                            now: Date().timeIntervalSince1970, includeLeftovers: true)
        o.includeProjects = true
        o.tmpRoot = d.path("tmp")
        let res = Scanner.scan(o)
        let inv = try #require(res.inventory)
        let app = try #require(inv.projects.first { $0.name == "app" })
        #expect(app.sessions.map(\.id) == ["S1"])
        #expect(app.branches.map(\.name) == ["main"])
        #expect(Scanner.run(o).stats.transcriptsScanned == res.report.stats.transcriptsScanned)
    }

    @Test func repoReachedOnlyFromASessionCwdGetsBranches() throws {
        let d = try TempDir()
        let repo = d.path("elsewhere/lib") // not under projectsDir
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try sh(repo, "git", "init", "-q", "-b", "main")
        _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
        try d.writeJSONL("claude/projects/-lib/S1.jsonl", [userPrompt(Date().timeIntervalSince1970 - base, cwd: repo.path)])
        try FileManager.default.createDirectory(at: d.path("claude/sessions"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d.path("Projects"), withIntermediateDirectories: true)
        var o = ScanOptions(claudeDir: d.path("claude"), projectsDir: d.path("Projects"), days: 14,
                            now: Date().timeIntervalSince1970, includeLeftovers: true)
        o.includeProjects = true
        o.tmpRoot = d.path("tmp")
        let lib = try #require(Scanner.scan(o).inventory?.projects.first { $0.name == "lib" })
        #expect(lib.branches.map(\.name) == ["main"])
    }

    @Test func noInventoryUnlessAsked() throws {
        let d = try TempDir()
        try FileManager.default.createDirectory(at: d.path("claude/projects"), withIntermediateDirectories: true)
        let o = ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 1, now: 0, includeLeftovers: false)
        #expect(Scanner.scan(o).inventory == nil)
    }
}
