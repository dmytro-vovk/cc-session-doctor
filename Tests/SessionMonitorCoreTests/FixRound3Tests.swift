import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct R3GitEnvTests {
    @Test func gitEnvironmentDisablesLazyFetch() {
        #expect(Run.gitEnv["GIT_NO_LAZY_FETCH"] == "1")
    }
}

private func git3(_ args: [String], _ dir: URL) throws {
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

private func plainRepo() throws -> (root: URL, wt: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("r3-\(UUID().uuidString)")
    let wt = root.appendingPathComponent("proj/.claude/worktrees/w")
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    try git3(["init", "-q", "-b", "main"], wt)
    try git3(["config", "user.email", "a@b"], wt)
    try git3(["config", "user.name", "t"], wt)
    try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
    try git3(["add", "-A"], wt)
    try git3(["commit", "-qm", "c"], wt)
    return (root, wt)
}

@Suite struct R3UpstreamTests {
    @Test func noUpstreamIsNilWithoutGitError() throws {
        let (root, wt) = try plainRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(r.upstream == nil)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func trackedLocalBranchReportsUpstream() throws {
        let (root, wt) = try plainRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        try git3(["branch", "base"], wt)
        try git3(["config", "branch.main.remote", "."], wt)
        try git3(["config", "branch.main.merge", "refs/heads/base"], wt)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(r.upstream == "base")
        #expect(r.ahead == 0)
    }

    @Test func detachedHeadHasNoUpstream() throws {
        let (root, wt) = try plainRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        try git3(["checkout", "-q", "--detach"], wt)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(r.upstream == nil)
        #expect(r.branch == nil)
    }
}

@Suite struct R3GoneUpstreamTests {
    /// The configured upstream ref is gone: `rev-parse @{u}` fails, which must not read as "no upstream".
    @Test func configuredButMissingUpstreamIsNotSafe() throws {
        let (root, wt) = try plainRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        try git3(["config", "branch.main.remote", "."], wt)
        try git3(["config", "branch.main.merge", "refs/heads/gone"], wt)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(r.upstream == "gone")
        #expect(!r.safeToRemove)
    }
}

@Suite struct R3DevKeyTests {
    @Test func negativeDeviceDoesNotTrap() {
        #expect(devKey(-1) == 0xFFFF_FFFF)
        #expect(devKey(5) == 5)
    }
}

@Suite struct R3DiskUsageTests {
    @Test func unreadableSubdirStillSizesTheTree() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("r3du-\(UUID().uuidString)")
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(count: 8192).write(to: root.appendingPathComponent("a.bin"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(WorktreeInspector.diskUsage(root.path) > 0)
    }
}
