import Foundation
import Testing
@testable import SessionMonitorCore

/// Every removed path: root is real, item is no link and of the right type, parent resolves inside the root.
@Suite struct RemovalGuardTests {
    let fm = FileManager.default

    @Test func plainFolderAndFileInsideRootPass() throws {
        let d = try TempDir()
        try d.write("root/a/f.txt", "x")
        let root = d.path("root").path
        #expect(RemovalGuard.refusal(d.path("root/a").path, root: root, kind: .directory) == nil)
        #expect(RemovalGuard.refusal(d.path("root/a/f.txt").path, root: root, kind: .regularFile) == nil)
        #expect(RemovalGuard.refusal(d.path("root/a").path, root: root, kind: .directory, direct: true) == nil)
    }

    @Test func linkIsRefusedAndNotFollowed() throws {
        let d = try TempDir()
        try d.write("elsewhere/keep.txt", "x")
        try fm.createDirectory(at: d.path("root"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: d.path("root/l"), withDestinationURL: d.path("elsewhere"))
        #expect(RemovalGuard.refusal(d.path("root/l").path, root: d.path("root").path, kind: .directory) == "is a symbolic link")
        // A trailing slash would make lstat follow the link.
        #expect(RemovalGuard.refusal(d.path("root/l").path + "/", root: d.path("root").path, kind: .directory) == "is not a plain path")
    }

    @Test func pathBehindALinkedParentIsRefused() throws {
        let d = try TempDir()
        try d.write("elsewhere/x/f.txt", "x")
        try fm.createDirectory(at: d.path("root"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: d.path("root/a"), withDestinationURL: d.path("elsewhere"))
        let why = RemovalGuard.refusal(d.path("root/a/x").path, root: d.path("root").path, kind: .directory)
        #expect(why?.hasPrefix("is outside") == true)
    }

    @Test func outOfRootWrongTypeMissingAndNotDirectAreRefused() throws {
        let d = try TempDir()
        try d.write("root/a/b/f.txt", "x")
        try d.write("other/g.txt", "x")
        let root = d.path("root").path
        #expect(RemovalGuard.refusal(d.path("other").path, root: root, kind: .directory)?.hasPrefix("is outside") == true)
        #expect(RemovalGuard.refusal(d.path("root/a/b/f.txt").path, root: root, kind: .directory) == "is not a folder")
        #expect(RemovalGuard.refusal(d.path("root/nope").path, root: root, kind: .directory) == "no longer there")
        #expect(RemovalGuard.refusal(d.path("root/a/b").path, root: root, kind: .directory, direct: true)?.hasPrefix("is not directly in") == true)
    }

    @Test func rootThatIsALinkRefusesEverything() throws {
        let d = try TempDir()
        try d.write("real/a/f.txt", "x")
        try fm.createSymbolicLink(at: d.path("root"), withDestinationURL: d.path("real"))
        #expect(RemovalGuard.refusal(d.path("root/a").path, root: d.path("root").path, kind: .directory)?.hasPrefix("its root") == true)
    }

    @Test func absentMeansNothingAtAllNotEvenADanglingLink() throws {
        let d = try TempDir()
        #expect(RemovalGuard.isAbsent(d.path("none").path))
        try fm.createSymbolicLink(at: d.path("dangling"), withDestinationURL: d.path("none"))
        #expect(!RemovalGuard.isAbsent(d.path("dangling").path))
        #expect(!RemovalGuard.isAbsent(d.url.path))
    }

    @Test func recheckContextFromReport() {
        var r = SampleReports.attention(now: 1_796_400_000)
        let c = RecheckContext(report: r)
        #expect(c.live.sessionIds == Set(r.live.map(\.sessionId)) && !c.live.unknown)
        #expect(c.liveCwds == r.live.compactMap(\.cwd))
        r.stats.sessionsDirError = "unreadable"
        #expect(RecheckContext(report: r).live.unknown)
    }

    @Test func gitWriteNeverRunsTheRepoHooks() throws {
        let d = try TempDir()
        let r = d.path("r")
        try fm.createDirectory(at: r, withIntermediateDirectories: true)
        try sh(r, "git", "init", "-q", "-b", "main")
        try sh(r, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
        try sh(r, "git", "branch", "m1")
        let marker = d.path("HOOKRAN").path
        try d.write("r/.git/hooks/reference-transaction", "#!/bin/sh\ntouch '\(marker)'\n")
        try sh(r, "chmod", "+x", ".git/hooks/reference-transaction")
        let sha = try sh(r, "git", "rev-parse", "m1").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(Run.gitWrite(["-C", r.path, "update-ref", "-d", "refs/heads/m1", sha]) != nil)
        #expect(!fm.fileExists(atPath: marker))
        #expect((try? sh(r, "git", "rev-parse", "--verify", "-q", "refs/heads/m1")) == nil)
        // Control: the hook is live without the override.
        _ = Run.gitOut(["-C", r.path, "branch", "m2"])
        #expect(fm.fileExists(atPath: marker))
    }
}
