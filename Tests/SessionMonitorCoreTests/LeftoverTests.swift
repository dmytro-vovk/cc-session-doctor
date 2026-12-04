import Foundation
import Testing
@testable import SessionMonitorCore

@discardableResult
func sh(_ dir: URL, _ args: String...) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = args
    p.currentDirectoryURL = dir
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw NSError(domain: "sh", code: Int(p.terminationStatus)) }
    return String(decoding: data, as: UTF8.self)
}

@Suite struct WorktreeTests {
    func facts() -> WorktreeFacts {
        WorktreeFacts(dirtyCount: 0, headOnBranch: true, upstream: nil, ahead: nil,
                      secretLikeIgnored: [], liveSession: false, gitError: false)
    }

    @Test func safeOnlyWhenNothingWouldBeLost() {
        #expect(WorktreeSafety.blockers(facts()).isEmpty)
        var f = facts(); f.dirtyCount = 3
        #expect(WorktreeSafety.blockers(f) == ["uncommitted_changes"])
        f = facts(); f.headOnBranch = false
        #expect(WorktreeSafety.blockers(f) == ["head_not_on_any_branch"])
        f = facts(); f.upstream = "origin/x"; f.ahead = 2
        #expect(WorktreeSafety.blockers(f) == ["unpushed_commits"])
        f = facts(); f.upstream = "origin/x"; f.ahead = 0
        #expect(WorktreeSafety.blockers(f).isEmpty)
        f = facts(); f.liveSession = true
        #expect(WorktreeSafety.blockers(f) == ["live_session"])
        f = facts(); f.secretLikeIgnored = [".env"]
        #expect(WorktreeSafety.blockers(f) == ["secret_like_ignored_files"])
        f = facts(); f.hasSubmodules = true
        #expect(WorktreeSafety.blockers(f) == ["submodules_not_checked"])
        f = facts(); f.gitError = true
        #expect(WorktreeSafety.blockers(f) == ["git_error"])
    }

    @Test func inspectsRealGitWorktrees() throws {
        let d = try TempDir()
        let repo = d.path("Projects/repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try sh(repo, "git", "init", "-q", "-b", "main")
        try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "init")
        try d.write("Projects/repo/.gitignore", ".env\nbuild/\n.claude/\n")
        try sh(repo, "git", "add", ".gitignore")
        try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "ignore")
        try sh(repo, "git", "worktree", "add", "-q", "--detach", ".claude/worktrees/clean")
        try sh(repo, "git", "worktree", "add", "-q", "-b", "feat", ".claude/worktrees/dirty")
        try d.write("Projects/repo/.claude/worktrees/dirty/new.txt", "x")
        try sh(repo, "git", "worktree", "add", "-q", "--detach", ".claude/worktrees/secret")
        try d.write("Projects/repo/.claude/worktrees/secret/.env", "TOKEN=x")
        try d.write("Projects/repo/.claude/worktrees/secret/build/out.o", "bin")

        let found = WorktreeInspector.discover(projectsDir: d.path("Projects")).map { $0.lastPathComponent }.sorted()
        #expect(found == ["clean", "dirty", "secret"])

        let live = [d.path("Projects/repo/.claude/worktrees/clean/sub").path]
        let clean = WorktreeInspector.inspect(d.path("Projects/repo/.claude/worktrees/clean"), liveCwds: live, now: Date().timeIntervalSince1970)
        #expect(clean.branch == nil)
        #expect(clean.headOnBranch == true)
        #expect(clean.dirtyCount == 0)
        #expect(clean.blockers == ["live_session"])

        let clean2 = WorktreeInspector.inspect(d.path("Projects/repo/.claude/worktrees/clean"), liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(clean2.safeToRemove)

        let dirty = WorktreeInspector.inspect(d.path("Projects/repo/.claude/worktrees/dirty"), liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(dirty.branch == "feat")
        #expect(dirty.dirtyCount == 1)
        #expect(!dirty.safeToRemove)

        let secret = WorktreeInspector.inspect(d.path("Projects/repo/.claude/worktrees/secret"), liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(secret.secretLikeIgnored == [".env"])
        #expect(secret.ignoredCount == 2)
        #expect(secret.blockers == ["secret_like_ignored_files"])
        #expect((secret.sizeBytes ?? 0) > 0)

        // A secret inside a wholly ignored directory must still be found.
        try sh(repo, "git", "worktree", "add", "-q", "--detach", ".claude/worktrees/nested")
        try d.write("Projects/repo/.claude/worktrees/nested/.gitignore", "config/\n.env\n")
        try d.write("Projects/repo/.claude/worktrees/nested/config/.env", "TOKEN=x")
        try d.write("Projects/repo/.claude/worktrees/nested/config/app.yml", "a: 1")
        try sh(d.path("Projects/repo/.claude/worktrees/nested"), "git", "add", ".gitignore")
        try sh(d.path("Projects/repo/.claude/worktrees/nested"), "git", "-c", "user.email=t@t", "-c", "user.name=t",
               "commit", "-q", "-m", "ignore config")
        try d.write("Projects/repo/.claude/worktrees/nested/node_modules/svc/.env", "TOKEN=x")
        let nested = WorktreeInspector.inspect(d.path("Projects/repo/.claude/worktrees/nested"), liveCwds: [], now: 0)
        #expect(nested.secretLikeIgnored == ["config/.env", "node_modules/svc/.env"])
        #expect(nested.blockers.contains("secret_like_ignored_files"))

        let notRepo = WorktreeInspector.inspect(d.path("Projects"), liveCwds: [], now: 0)
        #expect(notRepo.blockers.contains("git_error"))
    }
}

@Suite struct TranscriptFolderTests {
    @Test func classifiesByRecordedCwdNotFolderName() throws {
        let d = try TempDir()
        let existing = d.path("exists-dir")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try d.writeJSONL("projects/-a-claude-worktrees-x/S1.jsonl",
                         [["type": "queue-operation", "timestamp": ts(0)], userPrompt(1, cwd: d.path("gone-dir").path)])
        try d.writeJSONL("projects/-b/S2.jsonl", [userPrompt(1, cwd: existing.path)])
        try d.writeJSONL("projects/-c/S3.jsonl", [["type": "queue-operation", "timestamp": ts(0)]])
        let folders = TranscriptFolders.index(projectsRoot: d.path("projects"))
        let byName = Dictionary(uniqueKeysWithValues: folders.map { ($0.name, $0) })
        #expect(byName["-a-claude-worktrees-x"]?.cwdState == .gone)
        #expect(byName["-a-claude-worktrees-x"]?.isWorktree == true)
        #expect(byName["-a-claude-worktrees-x"]?.sessionCount == 1)
        #expect((byName["-a-claude-worktrees-x"]?.sizeBytes ?? 0) > 0)
        #expect(byName["-b"]?.cwdState == .exists)
        #expect(byName["-b"]?.isWorktree == false)
        #expect(byName["-c"]?.cwdState == .undetermined)
    }
}

@Suite struct ScanTests {
    @Test func endToEndReportFromFakeClaudeDir() throws {
        let d = try TempDir()
        let now = base + 3 * 3600
        let pid = getpid()
        try d.write("claude/sessions/\(pid).json", """
        {"pid":\(pid),"sessionId":"S1","cwd":"/tmp/repo","status":"idle","statusUpdatedAt":\(Int((now - 600) * 1000)),"name":"mine"}
        """)
        try d.write("claude/sessions/999999.json", #"{"pid":999999,"sessionId":"S9","status":"waiting"}"#)
        let out = try d.write("out/b2.out", "line\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: now - 3000)], ofItemAtPath: out.path)
        try d.writeJSONL("claude/projects/-tmp-repo/S1.jsonl", [
            userPrompt(0),
            assistant(1, id: "m1", content: [bashToolUse("tu1", command: "done task")]),
            bgResult(2, toolUseId: "tu1", taskId: "b1"),
            notification(3, taskId: "b1", status: "completed"),
            assistant(4, id: "m2", content: [bashToolUse("tu2", command: "ssh staging e2e")]),
            bgResult(5, toolUseId: "tu2", taskId: "b2", outputPath: out.path),
        ])
        let opts = ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: now, includeLeftovers: false)
        let r = Scanner.run(opts)
        #expect(r.live.map(\.sessionId) == ["S1"])
        #expect(r.staleSessionFiles == [999999])
        #expect(r.needsYou.map(\.sessionId) == ["S1"])
        #expect(r.backgroundTasks.map(\.id) == ["b2"])
        #expect(r.backgroundTasks.first?.state == .stuck)
        #expect(r.backgroundTasks.first?.outputIdleSeconds == 3000)
        #expect(r.live.first?.flags.map(\.kind) == ["stuck_task"])
        let json = try ReportEncoder.json(r)
        let obj = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(obj["schemaVersion"] as? Int == 1)
        #expect(obj["leftovers"] is NSNull || obj["leftovers"] == nil)
    }
}
