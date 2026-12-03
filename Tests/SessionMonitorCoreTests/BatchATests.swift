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

@Suite struct RunTimeoutTests {
    @Test func timesOutAndTerminatesHungChild() {
        let t0 = Date()
        let r = Run.out("/bin/sleep", ["5"], timeout: 0.5)
        #expect(r == nil)
        #expect(Date().timeIntervalSince(t0) < 2)
    }

    @Test func normalOutputStillReturned() {
        #expect(Run.out("/bin/echo", ["hi"]) == "hi\n")
    }

    @Test func largeOutputDoesNotDeadlock() {
        let r = Run.out("/usr/bin/head", ["-c", "2000000", "/dev/zero"], timeout: 10)
        #expect(r?.utf8.count == 2_000_000)
    }
}

@Suite struct TranscriptFolderScanTests {
    @Test func firstCwdStopsAtFirstMatch() throws {
        let d = try TempDir()
        let u = try d.write("a.jsonl", "{\"cwd\":\"/a\"}\n{\"x\":1}\n{\"x\":2}\n")
        var visited = 0
        try Lines.forEachLineWhile(u) { _ in visited += 1; return false }
        #expect(visited == 1)
        #expect(TranscriptFolders.firstCwd(u) == "/a")
    }
}
