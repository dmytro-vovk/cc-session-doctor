import Foundation
import Testing
@testable import SessionMonitorCore

/// Temp-repo helpers; local config only, never the user's global config.
func git5(_ args: [String], _ dir: URL) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = args
    p.currentDirectoryURL = dir
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    var env = ProcessInfo.processInfo.environment
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"; env["GIT_CONFIG_SYSTEM"] = "/dev/null"
    p.environment = env
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else {
        throw NSError(domain: "git5", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: args.joined(separator: " ")])
    }
}

func newRepo5(_ wt: URL) throws {
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    try git5(["init", "-q", "-b", "main"], wt)
    try git5(["config", "user.email", "a@b"], wt)
    try git5(["config", "user.name", "t"], wt)
}

func tmpWorktree5() -> (root: URL, wt: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("r5-\(UUID().uuidString)")
    return (root, root.appendingPathComponent("proj/.claude/worktrees/w"))
}

func write5(_ wt: URL, _ n: String, _ s: String) throws {
    try s.write(to: wt.appendingPathComponent(n), atomically: true, encoding: .utf8)
}

func touchFuture5(_ url: URL) throws {
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(100)], ofItemAtPath: url.path)
}

@Suite struct R5UpstreamTests {
    @Test func deletedUpstreamIsNotConfusedWithAPrefixSibling() throws {
        let (root, wt) = tmpWorktree5()
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try write5(wt, "f.txt", "hi\n")
        try git5(["add", "-A"], wt); try git5(["commit", "-qm", "c"], wt)
        try git5(["branch", "feat/x"], wt)
        try git5(["checkout", "-q", "-b", "foo"], wt)
        try git5(["config", "branch.foo.remote", "."], wt)
        try git5(["config", "branch.foo.merge", "refs/heads/feat"], wt)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(!r.blockers.contains("git_error"))
        #expect(r.blockers.contains("unpushed_commits"))
        #expect(r.ahead == nil)
    }
}

@Suite struct R5GitlinkTests {
    @Test func stagedRemovalOfAGitlinkIsDirtAndRunsNothing() throws {
        let (root, wt) = tmpWorktree5()
        let probe = root.appendingPathComponent("PWNED").path
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = wt.appendingPathComponent("sub")
        try newRepo5(sub)
        try write5(sub, ".gitattributes", "* filter=x\n"); try write5(sub, "g.txt", "hi\n")
        try git5(["add", "-A"], sub); try git5(["commit", "-qm", "c"], sub)
        try git5(["config", "filter.x.clean", "touch \(probe); cat"], sub)
        try touchFuture5(sub.appendingPathComponent("g.txt"))
        try git5(["add", "sub"], wt); try git5(["commit", "-qm", "c"], wt)
        try git5(["rm", "-q", "--cached", "sub"], wt)
        // Gone from disk too, so only the staged removal can show it.
        try FileManager.default.removeItem(at: sub)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(!FileManager.default.fileExists(atPath: probe))
        #expect(r.dirtyCount >= 1)
        #expect(!r.safeToRemove)
    }

    /// `submodule.<name>.ignore=all` must not hide the staged removal either.
    @Test func ignoreAllConfigDoesNotHideAStagedGitlinkRemoval() throws {
        let (root, wt) = tmpWorktree5()
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = wt.appendingPathComponent("sub")
        try newRepo5(sub)
        try write5(sub, "g.txt", "hi\n")
        try git5(["add", "-A"], sub); try git5(["commit", "-qm", "c"], sub)
        try write5(wt, ".gitmodules", "[submodule \"sub\"]\n\tpath = sub\n\turl = ./sub\n\tignore = all\n")
        try git5(["add", "sub", ".gitmodules"], wt); try git5(["commit", "-qm", "c"], wt)
        try git5(["config", "submodule.sub.ignore", "all"], wt)
        try git5(["config", "diff.ignoreSubmodules", "all"], wt)
        try git5(["rm", "-q", "--cached", "sub"], wt)
        try FileManager.default.removeItem(at: sub)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(r.dirtyCount >= 1)
    }
}

@Suite struct R5DriverNameTests {
    @Test func nonUTF8DriverNameFailsClosed() throws {
        let (root, wt) = tmpWorktree5()
        let probe = root.appendingPathComponent("PWNED").path
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try write5(wt, ".gitattributes", "* filter=x\n"); try write5(wt, "f.txt", "hi\n")
        try git5(["add", "-A"], wt); try git5(["commit", "-qm", "c"], wt)
        var bytes = Data("[filter \"".utf8); bytes.append(0xFF)
        bytes.append(Data("\"]\n\tclean = touch \(probe); cat\n".utf8))
        let f = try FileHandle(forWritingTo: wt.appendingPathComponent(".git/config"))
        f.seekToEndOfFile(); f.write(bytes); f.closeFile()
        try touchFuture5(wt.appendingPathComponent("f.txt"))
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(!FileManager.default.fileExists(atPath: probe))
        #expect(r.blockers == ["git_error"])
    }
}

@Suite struct R5HashTests {
    @Test func quotedLookingPathIsHashedAsItself() throws {
        let (root, wt) = tmpWorktree5()
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try write5(wt, "x", "same\n"); try write5(wt, "\"x\"", "same\n")
        try git5(["add", "-A"], wt); try git5(["commit", "-qm", "c"], wt)
        try write5(wt, "\"x\"", "different content\n")
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(r.dirtyCount == 1)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func pathWithTrailingCRAndNewlineIsHashedAsItself() throws {
        let (root, wt) = tmpWorktree5()
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try write5(wt, "y\r", "a\n"); try write5(wt, "z\nz", "b\n")
        try git5(["add", "-A"], wt); try git5(["commit", "-qm", "c"], wt)
        try touchFuture5(wt.appendingPathComponent("y\r")); try touchFuture5(wt.appendingPathComponent("z\nz"))
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(r.dirtyCount == 0)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func manyStatDirtyFilesAreHashedInBatches() throws {
        let (root, wt) = tmpWorktree5()
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<450 { try write5(wt, "f\(i).txt", "v\(i)\n") }
        try git5(["add", "-A"], wt); try git5(["commit", "-qm", "c"], wt)
        for i in 0..<450 { try touchFuture5(wt.appendingPathComponent("f\(i).txt")) }
        try write5(wt, "f449.txt", "changed!!\n"); try write5(wt, "f0.txt", "changed!!\n")
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(r.dirtyCount == 2)
        #expect(!r.blockers.contains("git_error"))
    }
}

@Suite struct R5HiddenBitTests {
    private func setup(_ body: (URL) throws -> Void) throws -> WorktreeReport {
        let (root, wt) = tmpWorktree5()
        try newRepo5(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try write5(wt, "f", "one\n"); try write5(wt, "g", "one\n"); try write5(wt, "h", "one\n")
        try git5(["add", "-A"], wt); try git5(["commit", "-qm", "c"], wt)
        try body(wt)
        return WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
    }

    @Test func modifiedSkipWorktreeFileIsDirty() throws {
        let r = try setup { wt in
            try git5(["update-index", "--skip-worktree", "f"], wt)
            try write5(wt, "f", "two!\n")
        }
        #expect(r.dirtyCount == 1)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func modifiedAssumeUnchangedFileIsDirty() throws {
        let r = try setup { wt in
            try git5(["update-index", "--assume-unchanged", "g"], wt)
            try write5(wt, "g", "two!\n")
        }
        #expect(r.dirtyCount == 1)
    }

    @Test func unmodifiedHiddenFilesAreNotDirty() throws {
        let r = try setup { wt in
            try git5(["update-index", "--skip-worktree", "f"], wt)
            try git5(["update-index", "--assume-unchanged", "g"], wt)
        }
        #expect(r.dirtyCount == 0)
    }

    @Test func skipWorktreeFileAbsentFromDiskIsNotDirty() throws {
        // Sparse checkout leaves skip-worktree files out on purpose.
        let r = try setup { wt in
            try git5(["config", "core.sparseCheckout", "true"], wt)
            try git5(["update-index", "--skip-worktree", "f"], wt)
            try FileManager.default.removeItem(at: wt.appendingPathComponent("f"))
        }
        #expect(r.dirtyCount == 0)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func skipWorktreeFileDeletedWithoutSparseCheckoutIsDirty() throws {
        let r = try setup { wt in
            try git5(["update-index", "--skip-worktree", "f"], wt)
            try FileManager.default.removeItem(at: wt.appendingPathComponent("f"))
        }
        #expect(r.dirtyCount == 1)
    }

    /// Both bits (`ls-files -v` tag `s`) under sparse checkout: left out on purpose, not a deletion.
    @Test func bothBitsAbsentUnderSparseCheckoutIsNotDirty() throws {
        let r = try setup { wt in
            // Bits first: with sparse checkout on, update-index re-applies the (absent) patterns.
            try git5(["update-index", "--skip-worktree", "f"], wt)
            try git5(["update-index", "--assume-unchanged", "f"], wt)
            try git5(["config", "core.sparseCheckout", "true"], wt)
            try FileManager.default.removeItem(at: wt.appendingPathComponent("f"))
        }
        #expect(r.dirtyCount == 0)
    }

    /// Git reads `yes`, `on`, `1` as true.
    @Test func sparseCheckoutSpelledYesCounts() throws {
        let r = try setup { wt in
            try git5(["config", "core.sparseCheckout", "yes"], wt)
            try git5(["update-index", "--skip-worktree", "f"], wt)
            try FileManager.default.removeItem(at: wt.appendingPathComponent("f"))
        }
        #expect(r.dirtyCount == 0)
    }

    /// The last value wins: an earlier `true` overridden by `false` is not sparse.
    @Test func overriddenSparseCheckoutIsNotSparse() throws {
        let r = try setup { wt in
            try git5(["config", "--add", "core.sparseCheckout", "true"], wt)
            try git5(["config", "--add", "core.sparseCheckout", "false"], wt)
            try git5(["update-index", "--skip-worktree", "f"], wt)
            try FileManager.default.removeItem(at: wt.appendingPathComponent("f"))
        }
        #expect(r.dirtyCount == 1)
    }

    /// With `core.fileMode=false` git ignores the exec bit, and so do we.
    @Test func execBitIgnoredWhenFileModeIsOff() throws {
        let r = try setup { wt in
            try git5(["config", "core.fileMode", "false"], wt)
            try git5(["update-index", "--assume-unchanged", "g"], wt)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wt.appendingPathComponent("g").path)
        }
        #expect(r.dirtyCount == 0)
    }

    @Test func execBitChangeOnHiddenFileIsDirty() throws {
        let r = try setup { wt in
            try git5(["update-index", "--assume-unchanged", "g"], wt)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wt.appendingPathComponent("g").path)
        }
        #expect(r.dirtyCount == 1)
    }

    @Test func assumeUnchangedFileAbsentFromDiskIsDirty() throws {
        let r = try setup { wt in
            try git5(["update-index", "--assume-unchanged", "g"], wt)
            try FileManager.default.removeItem(at: wt.appendingPathComponent("g"))
        }
        #expect(r.dirtyCount == 1)
    }
}
