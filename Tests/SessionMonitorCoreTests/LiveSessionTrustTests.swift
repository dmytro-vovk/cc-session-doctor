import Foundation
import Testing
@testable import SessionMonitorCore

/// Live-session files are trusted only as far as they can be checked (NOTES.md group 1 and 2).
@Suite struct LiveSessionTrustTests {
    /// A pid that is not a whole number in Int32 range (or is a bool) is not coerced into one.
    @Test func payloadPidMustBeAnExactInteger() {
        func pid(_ raw: String) -> Int32? {
            LiveSession.decode(Data(#"{"pid":\#(raw),"sessionId":"S"}"#.utf8))?.pid
        }
        #expect(pid("5") == 5)
        #expect(pid("5.7") == nil)
        #expect(pid("4294967301") == nil) // 2^32 + 5 would truncate to 5
        #expect(pid("true") == nil)
        #expect(pid("-1") == -1) // decodes; the file-name check rejects non-positive pids
    }

    @Test func coercedPidDoesNotPassTheNameCheck() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} } // deinit deletes the folder: keep it until the end
        try d.write("claude/sessions/5.json", #"{"pid":5.7,"sessionId":"A"}"#)
        try d.write("claude/sessions/6.json", #"{"pid":4294967302,"sessionId":"B"}"#)
        #expect(LiveSession.list(sessionsDir: d.path("claude/sessions")).sessions.isEmpty)
    }

    /// Without `startedAt`, the file's last write bounds the process start: the session's own process
    /// wrote it, a process that took over the pid later started after that.
    @Test func reusedPidIsCaughtByTheFileTimeWhenStartedAtIsMissing() throws {
        let p = try #require(ProcessProbe.startTime(pid: getpid()))
        var s = LiveSession(pid: getpid(), sessionId: "S")
        s.fileModifiedAt = p - 3600
        #expect(!ProcessProbe.isAlive(s))
        s.fileModifiedAt = p - 30 // the minute of slack for startedAt does not apply to the file time
        #expect(!ProcessProbe.isAlive(s))
        s.fileModifiedAt = p + 5
        #expect(ProcessProbe.isAlive(s))
        s.startedAt = p - 1 // startedAt, when present, still decides
        s.fileModifiedAt = p - 3600
        #expect(ProcessProbe.isAlive(s))
    }

    @Test func listRecordsTheFileTime() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let f = try d.write("claude/sessions/77.json", #"{"pid":77,"sessionId":"S"}"#)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: f.path)
        #expect(LiveSession.list(sessionsDir: d.path("claude/sessions")).sessions.first?.fileModifiedAt == 1_000_000)
    }

    /// One session file that cannot be read makes the live list incomplete: report it, keep the rest.
    @Test func unreadableSessionFileIsReported() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        try d.write("claude/sessions/11.json", #"{"pid":11,"sessionId":"A"}"#)
        let bad = try d.write("claude/sessions/12.json", #"{"pid":12,"sessionId":"B"}"#)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad.path) }
        let l = LiveSession.list(sessionsDir: d.path("claude/sessions"))
        #expect(l.sessions.map(\.pid) == [11])
        #expect(l.error?.contains("12.json") == true)
    }

    /// Unparseable files of gone processes and mismatched files stay skipped quietly (a stale copy).
    /// The pid must be one that is not running: a running pid's unparseable file is an error.
    @Test func malformedSessionFileIsNotAnError() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        #expect(!ProcessProbe.isAlive(pid: 999_998))
        try d.write("claude/sessions/999998.json", #"{"pid":999998,"sess"#)
        try d.write("claude/sessions/12.json", #"{"pid":13,"sessionId":"B"}"#)
        #expect(LiveSession.list(sessionsDir: d.path("claude/sessions")).error == nil)
    }

    /// With the sessions folder unreadable nobody knows which sessions ended, so no open task counts
    /// as being in an ended session.
    @Test func noEndedSessionCountWhenLiveSessionsAreUnknown() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let out = try d.write("out/b1.out", "x\n")
        try d.writeJSONL("claude/projects/-tmp-repo/S1.jsonl", [
            userPrompt(0),
            assistant(1, id: "m1", content: [bashToolUse("tu1", command: "make")]),
            bgResult(2, toolUseId: "tu1", taskId: "b1", outputPath: out.path),
        ])
        let sessions = d.path("claude/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        func scan() -> Report {
            Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: base + 60,
                                    includeLeftovers: false))
        }
        #expect(scan().stats.openTasksInEndedSessions == 1) // readable and empty: the session has ended
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sessions.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sessions.path) }
        let r = scan()
        #expect(r.stats.sessionsDirError != nil)
        #expect(r.stats.openTasksInEndedSessions == 0)
    }
}
