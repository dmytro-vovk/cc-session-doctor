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

@Suite struct TranscriptIndexTests {
    @Test func sizesOnlyFoldersWhoseCwdIsGone() throws {
        let d = try TempDir()
        let live = d.path("live-cwd")
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        let root = d.path("projects")
        try d.write("projects/-live/a.jsonl", "{\"cwd\":\"\(live.path)\"}\n" + String(repeating: "x", count: 5000) + "\n")
        try d.write("projects/-gone/a.jsonl", "{\"cwd\":\"\(d.path("no-such").path)\"}\n" + String(repeating: "x", count: 5000) + "\n")
        let idx = Dictionary(uniqueKeysWithValues: TranscriptFolders.index(projectsRoot: root).map { ($0.name, $0) })
        #expect(idx["-live"]?.cwdState == .exists)
        #expect(idx["-live"]?.sizeBytes == 0)
        #expect(idx["-gone"]?.cwdState == .gone)
        #expect((idx["-gone"]?.sizeBytes ?? 0) > 0)
    }
}

@Suite struct CwdStateTests {
    @Test func existingMissingAndUnmounted() throws {
        let d = try TempDir()
        #expect(TranscriptFolders.cwdState(d.url.path) == .exists)
        #expect(TranscriptFolders.cwdState(d.path("nope/x").path) == .gone)
        #expect(TranscriptFolders.cwdState("/Volumes/NoSuchVol-\(UUID().uuidString)/x") == .undetermined)
    }

    @Test func unreadableAncestorIsUndetermined() throws {
        let d = try TempDir()
        let locked = d.path("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(TranscriptFolders.cwdState(locked.appendingPathComponent("sub/x").path) == .undetermined)
    }
}

@Suite struct FirstCwdParsingTests {
    @Test func cwdWithEscapesOrSpacing() throws {
        let d = try TempDir()
        let a = try d.write("a.jsonl", "{\"cwd\": \"/a b\"}\n")
        let b = try d.write("b.jsonl", "{\"cwd\":\"/x\\\"y\"}\n")
        #expect(TranscriptFolders.firstCwd(a) == "/a b")
        #expect(TranscriptFolders.firstCwd(b) == "/x\"y")
    }
}

@Suite struct InspectCountsTests {
    @Test func dirtyAndIgnoredCounts() throws {
        let d = try TempDir()
        let repo = d.path("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try sh(repo, "git", "init", "-q", "-b", "main")
        try d.write("repo/.gitignore", "ignored.log\n")
        try d.write("repo/tracked.txt", "a")
        try sh(repo, "git", "add", ".")
        try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "init")
        try d.write("repo/tracked.txt", "b")      // modified
        try d.write("repo/untracked.txt", "u")    // untracked
        try d.write("repo/ignored.log", "i")      // ignored
        let r = WorktreeInspector.inspect(repo, liveCwds: [], now: 0)
        #expect(r.dirtyCount == 2)
        #expect(r.ignoredCount == 1)
    }
}

@Suite struct LiveSessionSymlinkTests {
    @Test func liveCwdViaSymlinkMatches() throws {
        let d = try TempDir()
        let real = d.path("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let wt = real.appendingPathComponent("wt")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        try sh(wt, "git", "init", "-q", "-b", "main")
        try FileManager.default.createSymbolicLink(at: d.path("link"), withDestinationURL: real)
        let viaLink = d.path("link/wt/sub").path
        let r = WorktreeInspector.inspect(wt, liveCwds: [viaLink], now: 0)
        #expect(r.liveSession)
    }
}
