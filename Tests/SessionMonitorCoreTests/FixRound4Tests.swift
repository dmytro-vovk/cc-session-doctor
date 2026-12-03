import Foundation
import Testing
@testable import SessionMonitorCore

/// Temp-repo helpers; local config only, never the user's global config.
private func git4(_ args: [String], _ dir: URL) throws {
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
}

private func newRepo(_ wt: URL) throws {
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    try git4(["init", "-q", "-b", "main"], wt)
    try git4(["config", "user.email", "a@b"], wt)
    try git4(["config", "user.name", "t"], wt)
}

private func touchFuture(_ url: URL) throws {
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(100)], ofItemAtPath: url.path)
}

private func tmpWorktree() -> (root: URL, wt: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("r4-\(UUID().uuidString)")
    return (root, root.appendingPathComponent("proj/.claude/worktrees/w"))
}

private func appendConfig(_ wt: URL, _ text: String) throws {
    let f = FileHandle(forWritingAtPath: wt.appendingPathComponent(".git/config").path)!
    f.seekToEndOfFile(); f.write(Data(text.utf8)); f.closeFile()
}

@Suite struct R4DirtCountTests {
    @Test func emptyNameFilterDriverIsNotRun() throws {
        let (root, wt) = tmpWorktree()
        let probe = root.appendingPathComponent("PWNED").path
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try "* filter=\n".write(to: wt.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try git4(["add", "-A"], wt); try git4(["commit", "-qm", "c"], wt)
        try appendConfig(wt, "[filter \"\"]\n\tclean = touch \(probe); cat\n")
        try touchFuture(wt.appendingPathComponent("f.txt"))
        _ = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(!FileManager.default.fileExists(atPath: probe))
    }

    @Test func gitlinkWithoutGitmodulesIsNotDescendedAndNotSafe() throws {
        let (root, wt) = tmpWorktree()
        let probe = root.appendingPathComponent("PWNED").path
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = wt.appendingPathComponent("sub")
        try newRepo(sub)
        try "* filter=x\n".write(to: sub.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try "hi\n".write(to: sub.appendingPathComponent("g.txt"), atomically: true, encoding: .utf8)
        try git4(["add", "-A"], sub); try git4(["commit", "-qm", "c"], sub)
        try git4(["config", "filter.x.clean", "touch \(probe); cat"], sub)
        try touchFuture(sub.appendingPathComponent("g.txt"))
        try git4(["add", "sub"], wt); try git4(["commit", "-qm", "c"], wt)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(!FileManager.default.fileExists(atPath: probe))
        // Not a git failure: the worktree's own facts are still read, and it is never safe.
        #expect(r.blockers == ["submodules_not_checked"])
        #expect(!r.safeToRemove)
    }

    @Test func onlyTouchedFileIsNotDirty() throws {
        let (root, wt) = tmpWorktree()
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try git4(["add", "-A"], wt); try git4(["commit", "-qm", "c"], wt)
        try touchFuture(wt.appendingPathComponent("f.txt"))
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(r.dirtyCount == 0)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func countsModifiedStagedUntrackedAndIgnored() throws {
        let (root, wt) = tmpWorktree()
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        func w(_ n: String, _ s: String) throws { try s.write(to: wt.appendingPathComponent(n), atomically: true, encoding: .utf8) }
        try w(".gitignore", "ign.txt\n"); try w("f.txt", "hi\n")
        try git4(["add", "-A"], wt); try git4(["commit", "-qm", "c"], wt)
        try w("f.txt", "changed\n")                       // modified
        try w("staged.txt", "s\n"); try git4(["add", "staged.txt"], wt) // staged new
        try w("untracked.txt", "u\n")                     // untracked
        try w("ign.txt", "i\n")                           // ignored
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(r.dirtyCount == 3)
        #expect(r.ignoredCount == 1)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func modifiedAndStagedSamePathCountsOnce() throws {
        let (root, wt) = tmpWorktree()
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        func w(_ n: String, _ s: String) throws { try s.write(to: wt.appendingPathComponent(n), atomically: true, encoding: .utf8) }
        try w("f.txt", "hi\n")
        try git4(["add", "-A"], wt); try git4(["commit", "-qm", "c"], wt)
        try w("f.txt", "two\n"); try git4(["add", "f.txt"], wt); try w("f.txt", "three\n")
        #expect(WorktreeInspector.inspect(wt, liveCwds: [], now: 0).dirtyCount == 1)
    }

    @Test func emptyNameKeyIsHonouredInEnv() throws {
        let (root, wt) = tmpWorktree()
        let probe = root.appendingPathComponent("PWNED").path
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try "* filter=\n".write(to: wt.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try appendConfig(wt, "[filter \"\"]\n\tclean = touch \(probe); cat\n")
        var env = WorktreeInspector.filterEnv(names: [""])
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        let o = Run.out("/usr/bin/git", ["-C", wt.path, "config", "--get", "filter..clean"], env: env)
        #expect(o == "\n")
    }
}

@Suite struct R4EmptyDirTests {
    @Test func emptyUntrackedDirectoryIsNotDirty() throws {
        let (root, wt) = tmpWorktree()
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try git4(["add", "-A"], wt); try git4(["commit", "-qm", "c"], wt)
        try FileManager.default.createDirectory(at: wt.appendingPathComponent("emptydir/inner"), withIntermediateDirectories: true)
        #expect(WorktreeInspector.inspect(wt, liveCwds: [], now: 0).dirtyCount == 0)
    }
}

@Suite struct R4ParserTests {
    @Test func emptyDriverNameIsParsed() {
        #expect(WorktreeInspector.filterDriverNames(fromNullConfig: "filter..clean\nv\0") == [""])
    }
}

/// Read-only comparison over the user's real worktrees; prints, asserts nothing. `CCSM_REAL_WORKTREES=1`.
@Suite struct R4RealWorktreeComparison {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CCSM_REAL_WORKTREES"] == "1"))
    func compare() {
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects")
        for wt in WorktreeInspector.discover(projectsDir: projects) {
            let status = Run.out("/usr/bin/git", Run.gitSafety + ["-C", wt.path, "status", "--porcelain", "-unormal"],
                                 env: Run.gitEnv)?.split(separator: "\n").count
            let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
            print("R4CMP \(wt.path) status=\(status.map(String.init) ?? "nil") dirtyCount=\(r.dirtyCount) blockers=\(r.blockers)")
        }
    }
}

@Suite struct R4UpstreamTests {
    @Test func tagSharingBranchNameStillFindsUpstream() throws {
        let (root, wt) = tmpWorktree()
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try git4(["add", "-A"], wt); try git4(["commit", "-qm", "c"], wt)
        try git4(["checkout", "-q", "-b", "foo"], wt)
        try git4(["tag", "foo"], wt)
        try git4(["config", "branch.foo.remote", "."], wt)
        try git4(["config", "branch.foo.merge", "refs/heads/main"], wt)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(r.branch == "foo")
        #expect(r.upstream == "main")
        #expect(r.ahead == 0)
    }

    @Test func detachedHeadHasNoUpstreamAndNoError() throws {
        let (root, wt) = tmpWorktree()
        try newRepo(wt)
        defer { try? FileManager.default.removeItem(at: root) }
        try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try git4(["add", "-A"], wt); try git4(["commit", "-qm", "c"], wt)
        try git4(["checkout", "-q", "--detach"], wt)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: 0)
        #expect(r.branch == nil && r.upstream == nil)
        #expect(!r.blockers.contains("git_error"))
    }
}

@Suite struct R4QueueOperationTests {
    private func endStatus(content: String) throws -> String? {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            assistant(0, id: "m1", content: [bashToolUse("tu1", command: "x")]),
            bgResult(1, toolUseId: "tu1", taskId: "b1"),
            ["type": "queue-operation", "operation": "enqueue", "timestamp": ts(5), "sessionId": "S1", "content": content],
        ])
        return try TranscriptScanner.scan(url: f).backgroundTasks.first?.endStatus
    }
    private static let body = "<task-notification>\n<task-id>b1</task-id>\n<status>completed</status></task-notification>"

    @Test func queuedUserPromptQuotingTheTagDoesNotClose() throws {
        #expect(try endStatus(content: "please look at " + Self.body) == nil)
    }
    @Test func queueOperationStartingWithTheTagStillCloses() throws {
        #expect(try endStatus(content: Self.body) == "completed")
    }
}

@Suite struct R4EnvironmentTests {
    private let inherited = ["GIT_DIR": "/evil", "GIT_CONFIG_COUNT": "1", "GIT_INDEX_FILE": "/evil/i", "GIT_WORK_TREE": "/w",
                             "PATH": "/usr/bin", "HOME": "/h", "GITHUB_TOKEN": "t"]

    @Test func scrubDropsInheritedGitVariablesAndKeepsOurs() {
        let e = Run.environment(inherited: inherited, extra: WorktreeInspector.filterEnv(names: ["x"]).merging(Run.gitEnv) { a, _ in a },
                                scrubGit: true)
        #expect(e["GIT_DIR"] == nil && e["GIT_INDEX_FILE"] == nil && e["GIT_WORK_TREE"] == nil)
        #expect(e["GIT_CONFIG_COUNT"] == "3") // ours, not the inherited "1"
        #expect(e["GIT_OPTIONAL_LOCKS"] == "0" && e["GIT_NO_LAZY_FETCH"] == "1" && e["LC_ALL"] == "C")
        #expect(e["PATH"] == "/usr/bin" && e["HOME"] == "/h" && e["GITHUB_TOKEN"] == "t")
    }

    @Test func scrubKeepsTheUsersOwnConfigLocation() {
        let e = Run.environment(inherited: ["GIT_CONFIG_GLOBAL": "/u/gc", "GIT_CONFIG_SYSTEM": "/u/sc", "GIT_CONFIG_NOSYSTEM": "1",
                                            "GIT_CONFIG_PARAMETERS": "'x=y'", "GIT_EXEC_PATH": "/evil"], extra: [:], scrubGit: true)
        #expect(e["GIT_CONFIG_GLOBAL"] == "/u/gc" && e["GIT_CONFIG_SYSTEM"] == "/u/sc" && e["GIT_CONFIG_NOSYSTEM"] == "1")
        #expect(e["GIT_CONFIG_PARAMETERS"] == nil && e["GIT_EXEC_PATH"] == nil)
    }

    @Test func withoutScrubInheritedVariablesStay() {
        let e = Run.environment(inherited: inherited, extra: [:], scrubGit: false)
        #expect(e["GIT_DIR"] == "/evil" && e["GIT_CONFIG_COUNT"] == "1")
    }

    @Test func inheritedKeyValuePairsDoNotSurviveAScrub() {
        let e = Run.environment(inherited: ["GIT_CONFIG_KEY_0": "core.pager", "GIT_CONFIG_VALUE_0": "evil"], extra: [:], scrubGit: true)
        #expect(e["GIT_CONFIG_KEY_0"] == nil && e["GIT_CONFIG_VALUE_0"] == nil)
    }
}
