import Foundation
import Testing
@testable import SessionMonitorCore

/// When the live list cannot be trusted, liveness must read as unknown (which blocks removals),
/// never as "nobody is live".
@Suite struct LiveFailClosedTests {
    /// A running process's session file that does not decode (caught mid-write, or a format change)
    /// leaves that session's liveness unknown.
    @Test func undecodableFileOfARunningPidIsAnError() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        try d.write("claude/sessions/\(getpid()).json", #"{"pid":"#) // truncated
        let r = LiveSession.list(sessionsDir: d.path("claude/sessions"))
        #expect(r.sessions.isEmpty)
        #expect(r.error != nil)
    }

    /// The same for a file whose fields were renamed.
    @Test func fileWithoutTheExpectedFieldsOfARunningPidIsAnError() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        try d.write("claude/sessions/\(getpid()).json", #"{"processId":\#(getpid()),"id":"S"}"#)
        #expect(LiveSession.list(sessionsDir: d.path("claude/sessions")).error != nil)
    }

    /// A leftover file last written before its pid's current process started belongs to an earlier
    /// process: the pid was reused, so it is stale, not a hidden live session.
    @Test func undecodableFileOlderThanItsPidsProcessIsIgnored() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        try d.write("claude/sessions/\(getpid()).json", #"{"pid":"#)
        let url = URL(fileURLWithPath: d.path("claude/sessions/\(getpid()).json").path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                                              ofItemAtPath: url.path)
        #expect(LiveSession.list(sessionsDir: d.path("claude/sessions")).error == nil)
    }

    /// A leftover file of a process that no longer exists is stale, not a sign of a live session.
    @Test func undecodableFileOfAGonePidIsIgnored() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let gone: Int32 = 999_999 // above macOS's pid range
        #expect(!ProcessProbe.isAlive(pid: gone))
        try d.write("claude/sessions/\(gone).json", "garbage")
        let r = LiveSession.list(sessionsDir: d.path("claude/sessions"))
        #expect(r.sessions.isEmpty && r.error == nil)
    }

    /// Claude Code has run (it left transcripts) but its sessions folder is gone: the format moved,
    /// so who is live is unknown.
    @Test func missingSessionsFolderAfterClaudeCodeRanIsAnError() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        try FileManager.default.createDirectory(at: d.path("claude/projects"), withIntermediateDirectories: true)
        #expect(LiveSession.list(sessionsDir: d.path("claude/sessions")).error != nil)
    }

    /// Nothing ever ran: no sessions folder and no transcripts is not an error.
    @Test func freshClaudeDirIsNotAnError() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        try FileManager.default.createDirectory(at: d.path("claude"), withIntermediateDirectories: true)
        let r = LiveSession.list(sessionsDir: d.path("claude/sessions"))
        #expect(r.sessions.isEmpty && r.error == nil)
    }
}
