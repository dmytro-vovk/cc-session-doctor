import Foundation
import Testing
@testable import SessionMonitorCore

/// Fixes for items triaged from NOTES.md "Observed, not fixed".
@Suite struct NotesFixCoreTests {
    /// A truncated or odd value must leave fileMode on (fail closed: exec-bit changes still count as dirt).
    @Test func coreBoolsFailClosedOnFileMode() {
        #expect(WorktreeInspector.coreBools(fromGetRegexp: "core.filemode false\n") == (sparse: false, fileMode: false))
        #expect(WorktreeInspector.coreBools(fromGetRegexp: "core.filemode tru") == (sparse: false, fileMode: true))
        #expect(WorktreeInspector.coreBools(fromGetRegexp: "core.sparsecheckout true\ncore.filemode true\n")
                == (sparse: true, fileMode: true))
        #expect(WorktreeInspector.coreBools(fromGetRegexp: "") == (sparse: false, fileMode: true))
        // A later scope's line cut right after the key must not leave an earlier `false` standing.
        #expect(WorktreeInspector.coreBools(fromGetRegexp: "core.filemode false\ncore.filemode") == (sparse: false, fileMode: true))
        #expect(WorktreeInspector.coreBools(fromGetRegexp: "core.filemode false\ncore.filemode ") == (sparse: false, fileMode: true))
        #expect(WorktreeInspector.coreBools(fromGetRegexp: "core.sparsecheckout true\ncore.sparse") == (sparse: false, fileMode: true))
    }

    /// A directory with read but no search bit: on macOS listing it fails too (EACCES), so this is
    /// reported through the same path as an unreadable one, not silently empty.
    @Test func sessionFilesThatCannotBeOpenedAreReported() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} } // deinit deletes the folder: keep it until the end
        try d.write("claude/sessions/123.json", #"{"pid":123,"sessionId":"S"}"#)
        let dir = d.path("claude/sessions")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        let l = LiveSession.list(sessionsDir: dir)
        #expect(l.sessions.isEmpty)
        #expect(l.error != nil)
    }

    @Test func shortTokenCounts() {
        #expect(TokenCount.short(999) == "999")
        #expect(TokenCount.short(966_000) == "966K")
        #expect(TokenCount.short(1_250_000) == "1.3M")
        #expect(TokenCount.short(1_234_000_000) == "1.2B")
        #expect(TokenCount.short(999_960_000) == "1.0B")
    }

    @Test func contextBloatDetailUsesTheSameUnitsAsTheContextColumn() {
        var s = TranscriptSummary(sessionId: "S", path: "/t/S.jsonl")
        s.maxContextTokens = 1_200_000
        let f = Health.flags(for: s, stuckTasks: 0, thresholds: Thresholds())
        #expect(f.first { $0.kind == "context_bloat" }?.detail == "max context 1.2M")
    }

    @Test func unreadableSessionsDirIsReportedNotEmpty() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} } // deinit deletes the folder: keep it until the end
        let dir = d.path("claude/sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: base,
                                        includeLeftovers: false))
        #expect(r.live.isEmpty)
        #expect(r.stats.sessionsDirError != nil)

        let missing = Scanner.run(ScanOptions(claudeDir: d.path("nothing"), projectsDir: nil, days: 14, now: base,
                                              includeLeftovers: false))
        #expect(missing.stats.sessionsDirError == nil) // no sessions dir yet is not an error
    }

    @Test func futureTaskTimesClampToZeroAndEmptyLiveCwdFallsBack() throws {
        let d = try TempDir()
        let now = base + 60
        let pid = getpid()
        try d.write("claude/sessions/\(pid).json", """
        {"pid":\(pid),"sessionId":"S1","cwd":"","status":"busy","statusUpdatedAt":\(Int(now * 1000))}
        """)
        let out = try d.write("out/b1.out", "x\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: now + 500)],
                                              ofItemAtPath: out.path)
        try d.writeJSONL("claude/projects/-tmp-repo/S1.jsonl", [
            userPrompt(0),
            assistant(1, id: "m1", content: [bashToolUse("tu1", command: "make")]),
            bgResult(600, toolUseId: "tu1", taskId: "b1", outputPath: out.path),
        ])
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: now,
                                        includeLeftovers: false))
        let t = try #require(r.backgroundTasks.first)
        #expect(t.ageSeconds == 0)
        #expect(t.outputIdleSeconds == 0)
        #expect(t.cwd == "/tmp/repo")
    }
}

@Suite struct DrainTimeoutTests {
    /// Output is only complete once the pipe reaches end of file. A grandchild that keeps it open past the
    /// drain wait can leave lines unread, so the call fails instead of returning a cut result.
    @Test func outputWithoutEndOfFileIsAFailure() throws {
        // The grandchild sleeps far past the 2 s drain wait (no timing margin to lose under load) and is
        // killed by its recorded pid afterwards.
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} } // deinit deletes the folder: keep it until the end
        let pidFile = d.path("pid").path
        #expect(Run.out("/bin/sh", ["-c", "echo hi; sleep 60 & echo $! > \"$1\"", "sh", pidFile],
                        acceptFailure: true) == nil)
        let pid = Int32((try? String(contentsOfFile: pidFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        #expect(pid != nil) // the shell ran and started the grandchild: nil came from the drain, not a launch failure
        if let pid { kill(pid, SIGTERM) }
        #expect(Run.out("/bin/sh", ["-c", "echo hi"], acceptFailure: true) == "hi\n")
    }
}

@Suite struct LiveSessionsUnknownTests {
    @Test func ruleBlocksWhenLiveSessionsAreUnknown() {
        var f = WorktreeFacts(dirtyCount: 0, headOnBranch: true, upstream: nil, ahead: nil,
                              secretLikeIgnored: [], liveSession: false, gitError: false)
        #expect(WorktreeSafety.blockers(f).isEmpty)
        f.liveSessionsUnknown = true
        #expect(WorktreeSafety.blockers(f) == ["live_sessions_unknown"])
        f.gitError = true
        #expect(WorktreeSafety.blockers(f) == ["git_error"])
    }

    /// A clean worktree is not safe to remove while nobody can tell whether a session is working in it.
    @Test func fullScanBlocksEveryWorktreeWhenSessionsCannotBeRead() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} } // deinit deletes the folder: keep it until the end
        let repo = d.path("Projects/repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try sh(repo, "git", "init", "-q", "-b", "main")
        try d.write("Projects/repo/.gitignore", ".claude/\n")
        try sh(repo, "git", "add", ".gitignore")
        try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "init")
        try sh(repo, "git", "worktree", "add", "-q", "-b", "w", ".claude/worktrees/w")
        let sessions = d.path("claude/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        func scan() -> [WorktreeReport] {
            Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: d.path("Projects"), days: 14,
                                    now: Date().timeIntervalSince1970 + 3600, // past the recently_active window
                                    includeLeftovers: true)).leftovers?.worktrees ?? []
        }
        #expect(scan().map(\.blockers) == [[]]) // readable: safe

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sessions.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sessions.path) }
        let w = scan()
        #expect(w.map(\.blockers) == [["live_sessions_unknown"]])
        #expect(w.first?.safeToRemove == false)
    }
}
