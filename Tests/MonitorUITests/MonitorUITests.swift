import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

func report(live: [LiveSessionReport] = [], needs: [NeedsYouItem] = [], tasks: [TaskReport] = [],
            health: [SessionHealth] = [], leftovers: Leftovers? = nil, at: Double = 1000) -> Report {
    Report(generatedAt: ISOTime.format(at), claudeDir: "/c", windowDays: 14, thresholds: Thresholds(),
           live: live, staleSessionFiles: [], needsYou: needs, backgroundTasks: tasks, health: health,
           leftovers: leftovers,
           stats: ScanStats(transcriptsScanned: 0, bytesScanned: 0, scanErrors: 0, openTasksInEndedSessions: 0, durationMs: 0))
}

func need(_ id: String, _ status: String, wait: Double = 60) -> NeedsYouItem {
    NeedsYouItem(pid: 1, sessionId: id, name: id, cwd: "/r", reason: status == "waiting" ? "input needed" : status,
                 status: status, waitSeconds: wait)
}

func task(_ id: String, _ state: TaskState) -> TaskReport {
    TaskReport(id: id, sessionId: "s", sessionName: "n", cwd: "/r", tool: "Bash", label: "make", startedAt: 0,
               ageSeconds: 100, state: state, outputPath: nil, outputBytes: nil, outputIdleSeconds: nil)
}

func health(_ id: String, live: Bool, last: Double) -> SessionHealth {
    SessionHealth(sessionId: id, cwd: "/r", live: live, lastActivity: last, activeSeconds: 0, tokens: TokenTotals(),
                  maxContextTokens: 0, compactions: 0, subagentCount: 0,
                  flags: [HealthFlag(kind: "long_session", detail: "9 h")])
}

func liveRow(_ id: String) -> LiveSessionReport {
    LiveSessionReport(pid: 1, sessionId: id, name: id, cwd: "/r", entrypoint: nil, status: "busy", waitingFor: nil,
                      statusAgeSeconds: 1, startedAt: nil, version: nil, transcriptFound: true, lastActivity: nil,
                      activeSeconds: nil, maxContextTokens: nil, compactions: nil, openBackgroundTasks: 0, flags: [])
}

@Suite struct BadgeTests {
    @Test func countsOnlyWaitingSessionsAndStuckTasks() {
        let r = report(needs: [need("a", "waiting"), need("b", "idle"), need("c", "waiting")],
                       tasks: [task("t1", .stuck), task("t2", .running), task("t3", .unknown)])
        let b = Badge(r)
        #expect(b.waiting == 2)
        #expect(b.stuck == 1)
        #expect(b.title == "3")
        #expect(b.symbol == "exclamationmark.bubble")
        let quiet = Badge(report(needs: [need("b", "idle")], tasks: [task("t2", .running)]))
        #expect(quiet.title == "")
        #expect(quiet.symbol == "bubble.left.and.bubble.right")
        #expect(Badge(nil).symbol == "hourglass")
    }
}

@Suite struct MergeTests {
    @Test func fastScanOverridesLiveDataAndKeepsFullScanHistory() {
        let full = report(live: [liveRow("old")], needs: [need("old", "idle")], tasks: [task("x", .stuck)],
                          health: [health("live1", live: true, last: 5), health("past", live: false, last: 3)],
                          leftovers: Leftovers(worktrees: [], worktreeBytes: 7, safeWorktreeBytes: 0,
                                               transcriptFolders: [], goneFolderBytes: 0), at: 100)
        let fast = report(live: [liveRow("new")], needs: [need("new", "waiting")], tasks: [task("y", .running)],
                          health: [health("live2", live: true, last: 9)], at: 200)
        let m = Merge.combine(full: full, fast: fast)
        #expect(m.live.map(\.sessionId) == ["new"])
        #expect(m.needsYou.map(\.sessionId) == ["new"])
        #expect(m.backgroundTasks.map(\.id) == ["y"])
        // Live health comes from the fast scan; past sessions from the full scan.
        #expect(m.health.map(\.sessionId) == ["live2", "live1", "past"])
        #expect(m.health.map(\.live) == [true, false, false])
        #expect(m.leftovers?.worktreeBytes == 7)
        #expect(m.generatedAt == fast.generatedAt)
        #expect(Merge.combine(full: nil, fast: fast).health.map(\.sessionId) == ["live2"])
    }

    @Test func sessionThatEndedSinceFullScanIsNoLongerLive() {
        let full = report(health: [health("gone", live: true, last: 5)])
        let fast = report()
        #expect(Merge.combine(full: full, fast: fast).health.map(\.live) == [false])
    }
}

@Suite struct FormatTests {
    @Test func durations() {
        #expect(Fmt.duration(nil) == "?")
        #expect(Fmt.duration(42) == "42s")
        #expect(Fmt.duration(600) == "10m")
        #expect(Fmt.duration(3 * 3600) == "3.0h")
        #expect(Fmt.duration(5 * 86400) == "5d")
    }

    @Test func shortPathsReplaceHomeAndKeepTail() {
        #expect(Fmt.path("/Users/me/Projects/a", home: "/Users/me") == "~/Projects/a")
        #expect(Fmt.path("/Users/me/Projects/repo/.claude/worktrees/feat-x", home: "/Users/me") == "repo › feat-x")
        #expect(Fmt.path(nil, home: "/h") == "?")
    }
}
