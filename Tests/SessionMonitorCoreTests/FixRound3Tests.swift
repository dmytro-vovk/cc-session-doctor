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
        // The upstream ref is gone (deleted on the remote): ahead is unknown, which blocks as unpushed;
        // it is not a git failure, so the worktree's other facts stay visible.
        #expect(r.ahead == nil)
        #expect(r.blockers == ["unpushed_commits"])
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
        #expect((WorktreeInspector.diskUsage(root.path) ?? 0) > 0)
    }
}

@Suite struct R3NotificationTests {
    private static let body = "<task-notification>\n<task-id>b1</task-id>\n<status>completed</status></task-notification>"

    private func status(_ extra: [String: Any]) throws -> String? {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            assistant(0, id: "m1", content: [bashToolUse("tu1", command: "x")]),
            bgResult(1, toolUseId: "tu1", taskId: "b1"),
            extra,
        ])
        return try TranscriptScanner.scan(url: f).backgroundTasks.first?.endStatus
    }
    private func entry(_ type: String, _ more: [String: Any]) -> [String: Any] {
        var e: [String: Any] = ["type": type, "timestamp": ts(5), "sessionId": "S1"]
        for (k, v) in more { e[k] = v }
        return e
    }

    @Test func queueOperationCloses() throws {
        #expect(try status(entry("queue-operation", ["operation": "enqueue", "content": Self.body])) == "completed")
    }
    @Test func queuedCommandAttachmentCloses() throws {
        let a: [String: Any] = ["type": "queued_command", "commandMode": "task-notification", "prompt": Self.body]
        #expect(try status(entry("attachment", ["attachment": a])) == "completed")
    }
    @Test func userEntryWithTaskNotificationOriginCloses() throws {
        let m: [String: Any] = ["role": "user", "content": Self.body]
        #expect(try status(entry("user", ["origin": ["kind": "task-notification"], "message": m])) == "completed")
    }
    @Test func quotedInToolResultDoesNotClose() throws {
        let m: [String: Any] = ["role": "user", "content": [["type": "tool_result", "tool_use_id": "zz", "content": Self.body]]]
        #expect(try status(entry("user", ["message": m])) == nil)
    }
    @Test func assistantTextDoesNotClose() throws {
        let m: [String: Any] = ["role": "assistant", "id": "m9", "content": [["type": "text", "text": Self.body]]]
        #expect(try status(entry("assistant", ["message": m])) == nil)
    }
    @Test func apiRequestBlobDoesNotClose() throws {
        #expect(try status(entry("api-request-blob", ["content": Self.body])) == nil)
    }
    @Test func promptSnapshotAttachmentDoesNotClose() throws {
        let a: [String: Any] = ["type": "prompt_snapshot", "prompt": Self.body]
        #expect(try status(entry("attachment", ["attachment": a])) == nil)
    }
}

@Suite struct R3CacheNameTests {
    @Test func defaultNameIsFixed() {
        #expect(TranscriptCache.defaultURL.lastPathComponent == "transcripts-v1.plist")
    }

    @Test func olderVersionFileIsNotLoadedAndIsOverwrittenInPlace() throws {
        let d = try TempDir()
        let file = d.path("transcripts-v1.plist")
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        try enc.encode(TranscriptCache.SavedFile(version: TranscriptCache.fileVersion - 1, entries: [:])).write(to: file)
        let c = TranscriptCache()
        #expect(!c.load(from: file))
        try c.save(to: file)
        let saved = try PropertyListDecoder().decode(TranscriptCache.SavedFile.self, from: Data(contentsOf: file))
        #expect(saved.version == TranscriptCache.fileVersion)
        #expect(TranscriptCache().load(from: file))
    }
}
