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
        #expect(SidebarSection.allCases.map(\.title) == ["Projects", "Sessions", "Background tasks", "Health", "Worktrees",
                                                         "Transcript folders"])
        #expect(SidebarSection.allCases.map(\.group) == ["Projects", "Now", "Now", "History", "Cleanup", "Cleanup"])
        #expect(Route(.worktrees, chip: "safe") == Route(section: .worktrees, selectedId: nil, chip: "safe"))
    }
}

func flaggedHealth(_ id: String, live: Bool, kinds: [String]) -> SessionHealth {
    var h = health(id, live: live, last: 5)
    h.flags = kinds.map { HealthFlag(kind: $0, detail: "\($0) detail") }
    return h
}

func worktree(_ name: String, safe: Bool, size: Int64 = 100) -> WorktreeReport {
    WorktreeReport(path: "/p/\(name)", repo: "repo", branch: "b", headOnBranch: true, dirtyCount: 0, upstream: "o/b",
                   ahead: 0, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: size, ageDays: 3, liveSession: false,
                   blockers: safe ? [] : ["unpushed_commits"])
}

func leftovers(_ w: [WorktreeReport], folders: [TranscriptFolder] = []) -> Leftovers {
    Leftovers(worktrees: w, worktreeBytes: w.reduce(0) { $0 + ($1.sizeBytes ?? 0) },
              safeWorktreeBytes: w.filter(\.safeToRemove).reduce(0) { $0 + ($1.sizeBytes ?? 0) },
              transcriptFolders: folders,
              goneFolderBytes: folders.filter { $0.cwdState == .gone }.reduce(0) { $0 + $1.sizeBytes })
}

@Suite struct AttentionListTests {
    var all: Report {
        var live = liveRow("L")
        live.pid = 42
        return report(live: [live], needs: [need("a", "waiting", wait: 240), need("b", "idle")],
                      tasks: [task("t1", .stuck), task("t2", .running), task("t3", .unknown)],
                      health: [flaggedHealth("L", live: true, kinds: ["context_bloat", "compaction_churn", "long_session"]),
                               flaggedHealth("P", live: false, kinds: ["long_session"]),
                               flaggedHealth("S", live: true, kinds: ["stuck_task"])],
                      leftovers: leftovers([worktree("w1", safe: true, size: 2_000), worktree("w2", safe: false)]))
    }

    @Test func defaultsShowOnlyWaitingAndStuck() {
        let l = Attention.list(all, prefs: AttentionPrefs(), now: 1000)
        #expect(l.rows.map(\.kind) == [.waiting, .stuck])
        #expect(l.hint == nil)
        let w = l.rows[0]
        #expect(w.title == "a")
        #expect(w.subtitle == "input needed · /r")
        #expect(w.trailing == "4m")
        #expect(w.route == Route(.sessions, selectedId: "1"))
        let s = l.rows[1]
        #expect(s.title == "make")
        #expect(s.monospaced)
        #expect(s.subtitle == "no output file · n")
        #expect(s.route == Route(.tasks, selectedId: "s/t1"))
    }

    @Test func optionalKindsAsRows() {
        let l = Attention.list(all, prefs: AttentionPrefs(flagged: .row, safe: .row), now: 1000)
        #expect(l.rows.map(\.kind) == [.waiting, .stuck, .flagged, .safe])
        let f = l.rows[2]
        #expect(f.title == "/r")
        #expect(f.subtitle == "context_bloat detail · compaction_churn detail")
        #expect(f.trailing == "live")
        #expect(f.route == Route(.sessions, selectedId: "42"))
        #expect(f.isOptional)
        let safe = l.rows[3]
        #expect(safe.title == "1 worktree safe to remove")
        #expect(safe.route == Route(.worktrees, chip: "safe"))
    }

    @Test func optionalKindsAsHint() {
        let l = Attention.list(all, prefs: AttentionPrefs(flagged: .hint, safe: .hint), now: 1000)
        #expect(l.rows.map(\.kind) == [.waiting, .stuck])
        #expect(l.hint == AttentionHint(text: "1 live session flagged · \(Fmt.bytes(2_000)) safe to remove",
                                        route: Route(.sessions)))
        let onlySafe = Attention.list(all, prefs: AttentionPrefs(flagged: .hidden, safe: .hint), now: 1000)
        #expect(onlySafe.hint?.route == Route(.worktrees, chip: "safe"))
    }

    @Test func zeroKindsAndUnscannedLeftoversAreOmitted() {
        var r = report(live: [liveRow("x")])
        #expect(Attention.list(r, prefs: AttentionPrefs(flagged: .row, safe: .row), now: 1000).rows.isEmpty)
        r.leftovers = leftovers([worktree("w2", safe: false)])
        let l = Attention.list(r, prefs: AttentionPrefs(flagged: .hint, safe: .hint), now: 1000)
        #expect(l.rows.isEmpty)
        #expect(l.hint == nil)
        #expect(Attention.list(nil, prefs: AttentionPrefs(), now: 0) == AttentionList(rows: [], hint: nil))
    }

    @Test func limitShowsFourAndAMoreRow() {
        let needs = (1...6).map { need("w\($0)", "waiting", wait: Double(100 * $0)) }
        let l = Attention.list(report(needs: needs), prefs: AttentionPrefs(), now: 1000)
        #expect(l.rows.count == 5)
        #expect(l.rows.last?.kind == .more)
        #expect(l.rows.last?.title == "2 more in the window")
        #expect(l.rows.last?.route == Route(.sessions))
        let five = Attention.list(report(needs: Array(needs.prefix(5))), prefs: AttentionPrefs(), now: 1000)
        #expect(five.rows.map(\.kind) == Array(repeating: .waiting, count: 5))
    }

    @Test func agesMoveWithTimeSinceTheScan() {
        let l = Attention.list(report(needs: [need("a", "waiting", wait: 60)], at: 1000), prefs: AttentionPrefs(), now: 1120)
        #expect(l.rows.first?.trailing == "3m")
    }
}

@Suite struct AttentionFixTests {
    @Test func waitingIdsAreUniqueWhenTwoProcessesShareASessionId() {
        var a = need("S", "waiting"); a.pid = 1
        var b = need("S", "waiting"); b.pid = 2
        let l = Attention.list(report(needs: [a, b]), prefs: AttentionPrefs(), now: 1000)
        #expect(l.rows.count == 2)
        #expect(Set(l.rows.map(\.id)).count == 2)
    }

    @Test func nonPositiveLimitIsClampedToOne() {
        let needs = (1...3).map { need("w\($0)", "waiting", wait: Double(100 * $0)) }
        let l = Attention.list(report(needs: needs), prefs: AttentionPrefs(), now: 1000, limit: 0)
        #expect(l.rows.count == 1)
        #expect(l.rows.first?.kind == .more)
        #expect(l.rows.first?.title == "3 more in the window")
    }
}
