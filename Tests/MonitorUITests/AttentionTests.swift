import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct StatusLineTests {
    @Test func loading() {
        #expect(StatusLine(nil) == StatusLine(level: .loading, title: "Scanning transcripts…", subtitle: nil))
    }

    @Test func clearWithZeroOneAndSeveralLiveSessions() {
        #expect(StatusLine(report()).subtitle == "No live sessions")
        let one = StatusLine(report(live: [liveRow("a")]))
        #expect(one.level == .clear)
        #expect(one.title == "All clear")
        #expect(one.subtitle == "1 live session, nothing needs you")
        #expect(StatusLine(report(live: [liveRow("a"), liveRow("b")])).subtitle == "2 live sessions, nothing needs you")
    }

    @Test func waitingStuckAndBoth() {
        let w = StatusLine(report(live: [liveRow("a")], needs: [need("a", "waiting"), need("b", "idle")]))
        #expect(w == StatusLine(level: .waiting, title: "1 waiting", subtitle: "1 live session"))
        let s = StatusLine(report(tasks: [task("t1", .stuck), task("t2", .stuck), task("t3", .running)]))
        #expect(s.level == .stuck)
        #expect(s.title == "2 stuck")
        let b = StatusLine(report(needs: [need("a", "waiting")], tasks: [task("t1", .stuck)]))
        #expect(b.level == .stuck)
        #expect(b.title == "1 waiting · 1 stuck")
    }

    @Test func flaggedSessionsAndSafeWorktreesNeverChangeIt() {
        let r = SampleReports.clear(now: 10_000)
        #expect(StatusLine(r).level == .clear)
    }
}

@Suite struct FmtTests {
    @Test func pluralTokensAndElapsed() {
        #expect(Fmt.plural(1, "live session") == "1 live session")
        #expect(Fmt.plural(0, "worktree") == "0 worktrees")
        #expect(Fmt.tokens(999) == "999")
        #expect(Fmt.tokens(966_000) == "966K")
        #expect(Fmt.tokens(1_250_000) == "1.3M")
        #expect(Fmt.elapsed(report(at: 1000), now: 1090) == 90)
        #expect(Fmt.elapsed(report(at: 1000), now: 900) == 0)
    }
}

@Suite struct SidebarSectionTests {
    @Test func titlesAndGroups() {
        #expect(SidebarSection.allCases.map(\.title) == ["Sessions", "Background tasks", "Health", "Worktrees",
                                                         "Transcript folders"])
        #expect(SidebarSection.allCases.map(\.group) == ["Now", "Now", "History", "Cleanup", "Cleanup"])
        #expect(Route(.worktrees, chip: "safe") == Route(section: .worktrees, selectedId: nil, chip: "safe"))
    }
}
