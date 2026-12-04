import Foundation
import Testing
@testable import SessionMonitorCore

/// Every list in a report is unique by the id the UI keys its rows on.
func expectUniqueIds(_ r: Report, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(Set(r.live.map(\.pid)).count == r.live.count, "live pids", sourceLocation: sourceLocation)
    #expect(Set(r.needsYou.map(\.pid)).count == r.needsYou.count, "needsYou pids", sourceLocation: sourceLocation)
    #expect(Set(r.backgroundTasks.map { "\($0.sessionId)/\($0.id)" }).count == r.backgroundTasks.count,
            "task ids", sourceLocation: sourceLocation)
    #expect(Set(r.health.map(\.sessionId)).count == r.health.count, "health ids", sourceLocation: sourceLocation)
}

@Suite struct UniqueIdTests {
    /// Only a `<pid>.json` whose payload names that same pid counts: file names are unique, so pids are.
    /// A copied or stale file naming another pid is neither a duplicate row nor a phantom session of
    /// whatever process now has the file-name pid.
    @Test func onlyFilesWhosePayloadPidMatchesTheNameCount() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} } // deinit deletes the folder: keep it until the end
        let me = getpid(), parent = getppid()
        try d.write("claude/sessions/\(me).json", #"{"pid":\#(me),"sessionId":"A","status":"waiting"}"#)
        try d.write("claude/sessions/\(parent).json", #"{"pid":\#(me),"sessionId":"B","status":"waiting"}"#)
        try d.write("claude/sessions/0\(me).json", #"{"pid":\#(me),"sessionId":"C","status":"idle"}"#) // not canonical
        let l = LiveSession.list(sessionsDir: d.path("claude/sessions"))
        #expect(l.sessions.map { "\($0.pid):\($0.sessionId)" } == ["\(me):A"])
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: base,
                                        includeLeftovers: false))
        expectUniqueIds(r)
    }

    /// A session id seen in two project folders (a copied transcript) gives one health entry and one
    /// set of tasks.
    @Test func sameSessionInTwoFoldersIsOneEntry() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let pid = getpid()
        try d.write("claude/sessions/\(pid).json", #"{"pid":\#(pid),"sessionId":"S1","status":"busy"}"#)
        for folder in ["-a", "-b"] {
            try d.writeJSONL("claude/projects/\(folder)/S1.jsonl", [
                userPrompt(0), assistant(1, id: "m1", cacheWrite: 900_000, content: [bashToolUse("tu1", command: "make")]),
                bgResult(2, toolUseId: "tu1", taskId: "b1"),
            ])
        }
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: base + 60,
                                        includeLeftovers: false))
        #expect(r.backgroundTasks.count == 1)
        #expect(r.health.map(\.sessionId) == ["S1"]) // flagged (context bloat), once
        expectUniqueIds(r)
    }
}
