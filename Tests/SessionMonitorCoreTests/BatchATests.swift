import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct BatchATests {
    /// A temp repo with one commit; returns (tempdir, repo URL).
    func makeRepo() throws -> (TempDir, URL) {
        let d = try TempDir()
        let repo = d.path("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try sh(repo, "git", "init", "-q", "-b", "main")
        try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "init")
        return (d, repo)
    }

    @Test func gitDoesNotRunRepoFsmonitor() throws {
        let (d, repo) = try makeRepo()
        let pwned = d.path("PWNED").path
        try sh(repo, "git", "config", "core.fsmonitor", "touch \(pwned); false")
        try d.write("repo/untracked.txt", "x")
        _ = WorktreeInspector.inspect(repo, liveCwds: [], now: 0)
        #expect(!FileManager.default.fileExists(atPath: pwned))
    }
}
