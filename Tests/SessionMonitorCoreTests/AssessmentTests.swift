import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct LiveSessionTests {
    @Test func decodesToleratingUnknownAndMissingFields() throws {
        let json = """
        {"pid":18421,"sessionId":"abc","cwd":"/x","startedAt":1796300753376,"version":"2.1.334",
         "kind":"interactive","entrypoint":"claude-desktop","name":"Box","status":"waiting",
         "waitingFor":"input needed","updatedAt":1796300817801,"statusUpdatedAt":1796300817000,
         "someNewField":{"a":[1,2]}}
        """
        let s = try #require(LiveSession.decode(Data(json.utf8)))
        #expect(s.pid == 18421)
        #expect(s.status == "waiting")
        #expect(s.waitingFor == "input needed")
        #expect(s.statusUpdatedAt == 1_796_300_817.0)
        let minimal = try #require(LiveSession.decode(Data(#"{"pid":1,"sessionId":"s"}"#.utf8)))
        #expect(minimal.status == nil)
        #expect(LiveSession.decode(Data(#"{"sessionId":"s"}"#.utf8)) == nil)
        #expect(LiveSession.decode(Data("nope".utf8)) == nil)
    }

    @Test func loadsOnlyPidJsonFiles() throws {
        let d = try TempDir()
        try d.write("sessions/12.json", #"{"pid":12,"sessionId":"a"}"#)
        try d.write("sessions/12.abc.key", "secret")
        try d.write("sessions/bad.json", "{")
        let all = LiveSession.load(sessionsDir: d.path("sessions"))
        #expect(all.map(\.pid) == [12])
    }

    @Test func currentProcessIsAliveAndBogusPidIsNot() {
        #expect(ProcessProbe.isAlive(pid: getpid()))
        #expect(!ProcessProbe.isAlive(pid: 999_999))
    }
}

@Suite struct NeedsYouTests {
    func s(_ pid: Int32, _ status: String?, waitingFor: String? = nil, at: Double) -> LiveSession {
        LiveSession(pid: pid, sessionId: "s\(pid)", cwd: "/r\(pid)", kind: nil, entrypoint: nil, status: status,
                    waitingFor: waitingFor, name: "n\(pid)", startedAt: nil, updatedAt: nil, statusUpdatedAt: at, version: nil)
    }

    @Test func waitingFirstThenIdleLongestWaitFirstBusyAndDeadExcluded() {
        let now = 10_000.0
        let items = NeedsYou.items(
            live: [s(1, "idle", at: 9000), s(2, "waiting", waitingFor: "input needed", at: 9500),
                   s(3, "busy", at: 1), s(4, "idle", at: 5000), s(5, "waiting", at: 100)],
            isAlive: { $0 != 5 }, now: now)
        #expect(items.map(\.pid) == [2, 4, 1])
        #expect(items[0].reason == "input needed")
        #expect(items[0].waitSeconds == 500)
        #expect(items[1].reason == "idle")
    }
}

@Suite struct TaskAssessmentTests {
    let th = Thresholds()
    func task(start: Double) -> BackgroundTask {
        BackgroundTask(id: "b", label: "x", tool: "Bash", startedAt: start, endedAt: nil, endStatus: nil,
                       outputPath: "/o", timedOutAfterMs: nil)
    }

    @Test func stuckNeedsBothAgeAndNoOutputGrowth() {
        let now = 100_000.0
        // Old and silent for 40 min -> stuck.
        #expect(TaskAssessment.state(task(start: now - 7200), sessionAlive: true,
                                     output: .init(mtime: now - 2400, size: 5), now: now, thresholds: th) == .stuck)
        // Old but still writing -> running.
        #expect(TaskAssessment.state(task(start: now - 7200), sessionAlive: true,
                                     output: .init(mtime: now - 10, size: 5), now: now, thresholds: th) == .running)
        // Young and silent -> running.
        #expect(TaskAssessment.state(task(start: now - 600), sessionAlive: true,
                                     output: .init(mtime: now - 600, size: 0), now: now, thresholds: th) == .running)
        // No output info -> unknown, never guessed stuck.
        #expect(TaskAssessment.state(task(start: now - 7200), sessionAlive: true,
                                     output: nil, now: now, thresholds: th) == .unknown)
        // Owning session gone.
        #expect(TaskAssessment.state(task(start: now - 7200), sessionAlive: false,
                                     output: .init(mtime: now, size: 1), now: now, thresholds: th) == .sessionEnded)
    }
}

@Suite struct HealthTests {
    @Test func cacheRebuildDetailIsSingularForOne() {
        var s = TranscriptSummary(sessionId: "S", path: "/p")
        s.maxCacheWrite = 208_000
        func detail() -> String? {
            Health.flags(for: s, stuckTasks: 0, thresholds: Thresholds()).first { $0.kind == "cache_rebuild" }?.detail
        }
        s.cacheRebuilds = 1
        #expect(detail() == "1 request re-cached > 200K, max 208K")
        s.cacheRebuilds = 2
        #expect(detail() == "2 requests re-cached > 200K, max 208K")
    }

    @Test func stuckTaskDetailIsSingularForOne() {
        let s = TranscriptSummary(sessionId: "S", path: "/p")
        func detail(_ n: Int) -> String? {
            Health.flags(for: s, stuckTasks: n, thresholds: Thresholds()).first { $0.kind == "stuck_task" }?.detail
        }
        #expect(detail(1) == "1 stuck background task")
        #expect(detail(2) == "2 stuck background tasks")
    }

    @Test func flagsAtThresholds() {
        var s = TranscriptSummary(sessionId: "S", path: "/p")
        #expect(Health.flags(for: s, stuckTasks: 0, thresholds: Thresholds()).isEmpty)
        s.activeSeconds = 8 * 3600 + 1
        s.maxContextTokens = 800_001
        s.compactions = 2
        s.cacheRebuilds = 3
        s.tokens = TokenTotals(input: 1, cacheRead: 10, cacheCreation: 10, output: 10)
        s.subagentTokens = 100
        let kinds = Health.flags(for: s, stuckTasks: 1, thresholds: Thresholds()).map(\.kind)
        #expect(kinds == ["long_session", "context_bloat", "compaction_churn", "cache_rebuild",
                          "subagent_heavy", "stuck_task"])
        var t = TranscriptSummary(sessionId: "S", path: "/p")
        t.activeSeconds = 8 * 3600
        t.maxContextTokens = 800_000
        t.compactions = 1
        t.subagentCount = 100
        #expect(Health.flags(for: t, stuckTasks: 0, thresholds: Thresholds()).isEmpty)
        t.subagentCount = 101
        #expect(Health.flags(for: t, stuckTasks: 0, thresholds: Thresholds()).map(\.kind) == ["subagent_heavy"])
    }
}
