import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct ReviewFix2Tests {
    let now = 1_796_400_000.0

    func session(_ id: String, cwd: String?, state: CwdState? = nil) -> ProjectSession {
        ProjectSession(id: id, title: nil, cwd: cwd, paths: ["/c/\(id).jsonl"], bytes: 10, subagentCount: nil,
                       lastActivity: now, inWindow: true, worktree: nil, flags: [], cwdState: state)
    }

    func report(waitingId: String, cwd: String) -> Report {
        var r = SampleReports.clear(now: now)
        let l = LiveSessionReport(pid: 1, sessionId: waitingId, name: "W", cwd: cwd, entrypoint: "cli", status: "waiting",
                                  waitingFor: "permission prompt", statusAgeSeconds: 5, startedAt: now - 100, version: "1",
                                  transcriptFound: true, lastActivity: now, activeSeconds: 1, maxContextTokens: 1,
                                  compactions: 0, openBackgroundTasks: 0, flags: [])
        r.live = [l]
        r.backgroundTasks = []
        r.needsYou = [NeedsYouItem(pid: 1, sessionId: waitingId, name: "W", cwd: cwd, reason: "permission prompt",
                                   status: "waiting", waitSeconds: 5)]
        return r
    }

    @Test func undeterminedSessionIsTaggedUnknownFolder() {
        let p = Project(id: "norepo", kind: .noRepo, name: "No repo", path: nil,
                        sessions: [session("U", cwd: "/Volumes/Off/x", state: .undetermined)])
        let rows = ProjectRows.transcriptRows(p, live: LiveState(sessionIds: [], unknown: false), now: now)
        #expect(rows.first?.tags.contains { $0.text == "unknown folder" } == true)
    }

    @Test func waitingCountsOnlyInTheProjectOfItsLiveCwd() {
        let inv = ProjectInventory(projects: [
            Project(id: "repo:/A", kind: .repo, name: "A", path: "/A", sessions: [session("W", cwd: "/A")]),
            Project(id: "repo:/B", kind: .repo, name: "B", path: "/B"),
        ], generatedAt: now)
        let rows = ProjectRows.list(inv, report: report(waitingId: "W", cwd: "/B/sub"))
        #expect(rows.first { $0.id == "repo:/B" }?.subtitle.contains("1 waiting") == true)
        #expect(rows.first { $0.id == "repo:/A" }?.subtitle.contains("waiting") == false)
        #expect(rows.first { $0.id == "repo:/A" }?.tone != .attention)
    }

    @Test func goneRowShowsWaitingSessions() {
        let inv = ProjectInventory(projects: [
            Project(id: "gone:/g", kind: .gone, name: "g", path: "/g", sessions: [session("W", cwd: "/g")]),
        ], generatedAt: now)
        let row = ProjectRows.list(inv, report: report(waitingId: "W", cwd: "/g/x")).first { $0.id == ProjectRows.goneId }
        #expect(row?.subtitle.contains("1 waiting") == true)
        #expect(row?.tone == .attention)
    }
}
