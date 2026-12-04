import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Fixes for items triaged from NOTES.md "Observed, not fixed".
@Suite struct NotesFixUITests {
    /// "-" followed by a combining mark is one grapheme that does not equal "-", but its first byte is a dash.
    @Test func noResumeCommandForAnIdWhoseFirstByteIsADash() {
        #expect(Resume.command(sessionId: "-\u{0301}x", cwd: "/r") == nil)
    }

    /// `cd -` (with or without `--`) goes to the previous directory; only absolute folders get a command.
    @Test func noResumeCommandForARelativeFolder() {
        #expect(Resume.command(sessionId: "abc", cwd: "-") == nil)
        #expect(Resume.command(sessionId: "abc", cwd: "repo") == nil)
        #expect(Resume.command(sessionId: "abc", cwd: "/r") == "cd '/r' && claude --resume abc")
    }

    @Test func tokensAboveAThousandMillionUseB() {
        #expect(Fmt.tokens(1_234_000_000) == "1.2B")
        #expect(Fmt.tokens(1_250_000) == "1.3M")
    }

    @Test func durationDashForUnknownAndZeroForNegative() {
        #expect(Fmt.duration(nil) == "–")
        #expect(Fmt.duration(-5) == "0s")
    }

    @Test func emptyPathReadsAsUnknown() {
        #expect(Fmt.path("") == "?")
        let h = SessionHealth(sessionId: "P", cwd: "", live: false, lastActivity: 900, activeSeconds: 0,
                              tokens: TokenTotals(), maxContextTokens: 0, compactions: 0, subagentCount: 0, flags: [])
        #expect(Rows.health(report(health: [h]), now: 1000)[0].folder == "?")
    }

    @Test func waitingSubtitleFallsBackToTheHealthFolder() {
        var n = need("S", "waiting")
        n.cwd = nil
        var h = health("S", live: true, last: 900)
        h.cwd = "/x"
        let items = Attention.list(report(needs: [n], health: [h]), prefs: AttentionPrefs(), now: 1000).rows
        #expect(items.first?.subtitle == "input needed · \(Fmt.path("/x"))")
    }

    @Test func whitespaceOnlyFilterCountsAsNoFilter() {
        #expect(emptyState(total: 3, shown: 0, filter: "   ", section: .health) == "Nothing matches this chip")
        #expect(emptyState(total: 3, shown: 0, filter: " ab ", section: .health) == "Nothing matches “ab”")
    }

    @Test func unreadableSessionsDirIsNotAllClear() {
        var r = report()
        r.stats.sessionsDirError = "Permission denied"
        let s = StatusLine(r)
        #expect(s.level == .stuck)
        #expect(s.title == "Can't read live sessions")
        #expect(s.subtitle == "Permission denied")
        #expect(Summaries.emptyText(.sessions, r) == "Can't read live sessions: Permission denied")
        #expect(Summaries.emptyText(.sessions, report()) == "No live sessions")
        // The menu bar icon must not look clear either.
        #expect(Badge(r).symbol == "exclamationmark.triangle")
        #expect(Badge(report()).symbol == "bubble.left.and.bubble.right")
        #expect(Summaries.text(.sessions, r) == "Can't read live sessions")
    }
}

@Suite struct ChipFlowTests {
    @Test func wrapsWhenTheNextChipDoesNotFit() {
        let sizes = [CGSize(width: 40, height: 20), CGSize(width: 50, height: 20), CGSize(width: 30, height: 20)]
        let f = ChipFlow.frames(sizes, width: 100, spacing: 6, lineSpacing: 4)
        #expect(f.origins == [CGPoint(x: 0, y: 0), CGPoint(x: 46, y: 0), CGPoint(x: 0, y: 24)])
        #expect(f.size == CGSize(width: 96, height: 44))
        let one = ChipFlow.frames(sizes, width: .infinity, spacing: 6, lineSpacing: 4)
        #expect(one.size == CGSize(width: 132, height: 20))
        // The measured width must be exactly what the wrap test compares against: placing at that
        // width keeps one line (summing then subtracting the spacing could round 1 ulp low).
        let odd = [CGSize(width: 194, height: 20), CGSize(width: 50 + pow(2, -46) + pow(2, -47), height: 20)]
        let m = ChipFlow.frames(odd, width: 300, spacing: 6, lineSpacing: 4)
        #expect(ChipFlow.frames(odd, width: m.size.width, spacing: 6, lineSpacing: 4).size.height == 20)
        #expect(ChipFlow.frames([CGSize(width: 150, height: 20)], width: 100, spacing: 6, lineSpacing: 4).origins
                == [CGPoint(x: 0, y: 0)]) // a chip wider than the line still goes first, on its own line
    }
}

@Suite struct RelabelUnknownTests {
    /// The app relabels the full scan's worktrees after every fast scan: one that cannot read the
    /// sessions folder makes every worktree unsafe until the next full scan.
    @Test func fastScanThatCannotReadSessionsBlocksEveryWorktree() {
        let l = leftovers([worktree("w1", safe: true), worktree("w2", safe: false)])
        let r = Merge.relabel(l, liveCwds: [], liveUnknown: true, resolve: { $0 })
        #expect(r.worktrees.map(\.blockers) == [["live_sessions_unknown"], ["unpushed_commits", "live_sessions_unknown"]])
        #expect(r.safeWorktreeBytes == 0)
        #expect(Merge.relabel(l, liveCwds: [], liveUnknown: false, resolve: { $0 }).worktrees[0].blockers.isEmpty)

        var full = report(leftovers: l)
        full.stats.sessionsDirError = nil
        var fast = report()
        fast.stats.sessionsDirError = "Permission denied"
        #expect(Merge.combine(full: full, fast: fast, resolve: { $0 }).leftovers?.worktrees.allSatisfy { !$0.safeToRemove } == true)
    }
}

@Suite struct RelabelPartialTests {
    /// A partly readable sessions folder still names the worktrees its readable sessions are in.
    @Test func unknownStillMarksTheLiveSessionsThatWereRead() {
        var w = worktree("w1", safe: true)
        w.path = "/p/w1"
        let r = Merge.relabel(leftovers([w]), liveCwds: ["/p/w1"], liveUnknown: true, resolve: { $0 })
        #expect(r.worktrees[0].blockers == ["live_session", "live_sessions_unknown"])
        #expect(r.worktrees[0].liveSession)
    }
}

@Suite struct RelabelOrderTests {
    /// Relabel keeps the blockers in the safety rule's order, whatever order they arrive in.
    @Test func liveSessionGoesBeforeUnknownAndSecrets() {
        var w = worktree("w1", safe: true)
        w.path = "/p/w1"
        w.blockers = ["live_sessions_unknown", "secret_like_ignored_files"]
        let r = Merge.relabel(leftovers([w]), liveCwds: ["/p/w1"], resolve: { $0 })
        #expect(r.worktrees[0].blockers == ["live_session", "live_sessions_unknown", "secret_like_ignored_files"])
    }

    /// A later fast scan that reads the folder again does not clear it: sessions may have run unseen,
    /// and only a full scan has fresh git facts.
    @Test func unknownStaysUntilTheNextFullScan() {
        var full: Report? = report(leftovers: leftovers([worktree("w1", safe: true)]))
        var bad = report()
        bad.stats.sessionsDirError = "Permission denied"
        _ = Merge.step(full: &full, fast: bad, resolve: { $0 })
        let later = Merge.step(full: &full, fast: report(), resolve: { $0 })
        #expect(later.leftovers?.worktrees[0].blockers == ["live_sessions_unknown"])
    }
}

@Suite struct MergeUniqueIdTests {
    /// Merging keeps the report unique: live data comes only from the fast scan, history only for sessions
    /// the fast scan does not have.
    @Test func combinedReportHasNoRepeatedIds() {
        var full: Report? = report(live: [liveRow("A")], needs: [need("A", "waiting")], tasks: [task("t1", .running)],
                                   health: [health("A", live: true, last: 5), health("B", live: false, last: 3)])
        var a = liveRow("A"); a.pid = 7
        let fast = report(live: [a], needs: [need("A", "waiting")], tasks: [task("t1", .stuck)],
                          health: [health("A", live: true, last: 9)])
        // A new full scan carrying over the old one's entries (one in both, one only in the old).
        var old = report(health: [health("A", live: true, last: 5), health("C", live: false, last: 2)])
        old.health[1].transcriptPath = "/t/C.jsonl"
        let carried = Merge.carryOver(oldFull: old, newFull: report(health: [health("A", live: true, last: 9)]),
                                      since: 0, bornAfter: { _ in true })
        #expect(carried.health.map(\.sessionId).sorted() == ["A", "C"])
        for r in [Merge.combine(full: full, fast: fast, resolve: { $0 }), Merge.step(full: &full, fast: fast, resolve: { $0 })] {
            #expect(Set(r.live.map(\.pid)).count == r.live.count)
            #expect(Set(r.needsYou.map(\.pid)).count == r.needsYou.count)
            #expect(Set(r.backgroundTasks.map { "\($0.sessionId)/\($0.id)" }).count == r.backgroundTasks.count)
            #expect(r.health.map(\.sessionId).sorted() == ["A", "B"])
        }
    }
}

@Suite struct UnknownLiveSessionsUITests {
    @Test func durationOfANonFiniteOrHugeValueDoesNotTrap() {
        #expect(Fmt.duration(.infinity) == "–")
        #expect(Fmt.duration(.nan) == "–")
        #expect(Fmt.duration(1e300) == "–")
        #expect(Fmt.duration(3 * 86400) == "3d")
    }

    /// The Sessions badge must not vanish (count 0) when the folder cannot be read.
    @Test func sessionsBadgeShowsUnknown() {
        var r = report()
        r.stats.sessionsDirError = "Permission denied"
        let b = Summaries.badge(.sessions, r)
        #expect(b.label == "?")
        #expect(b.alert)
        #expect(Summaries.badge(.sessions, report()).label == nil)
        #expect(Summaries.badge(.sessions, report(live: [liveRow("A")])).label == "1")
    }
}

/// One unreadable session file leaves the sessions that were read: show them, marked incomplete (NOTES.md group B).
@Suite struct PartialLiveSessionsUITests {
    func partial() -> Report {
        var r = report(live: [liveRow("A"), liveRow("B")], needs: [need("A", "waiting")], tasks: [task("t1", .stuck)])
        r.stats.sessionsDirError = "cannot read 12.json: Permission denied"
        return r
    }

    @Test func statusLineKeepsTheKnownCounts() {
        let s = StatusLine(partial())
        #expect(s.level == .stuck)
        #expect(s.title == "Can't read all live sessions")
        #expect(s.subtitle == "1 waiting · 1 stuck · 2 live sessions · cannot read 12.json: Permission denied")
        var none = report()
        none.stats.sessionsDirError = "Permission denied"
        #expect(StatusLine(none).title == "Can't read live sessions")
        #expect(StatusLine(none).subtitle == "Permission denied")
    }

    @Test func toolbarAndBadgesMarkTheCountsIncomplete() {
        let r = partial()
        #expect(Summaries.text(.sessions, r) == "2 live · 1 waiting · incomplete")
        #expect(Summaries.badge(.sessions, r).label == "2?")
        #expect(Summaries.text(.tasks, r) == "1 open · 1 stuck · incomplete")
        #expect(Summaries.badge(.tasks, r).label == "1?")
        var none = report()
        none.stats.sessionsDirError = "Permission denied"
        #expect(Summaries.text(.sessions, none) == "Can't read live sessions")
        #expect(Summaries.text(.tasks, none) == "Can't read live sessions")
        #expect(Summaries.badge(.tasks, none).label == "?")
        #expect(Summaries.badge(.tasks, report()).label == nil)
    }

    /// The ended-session count needs the full live list; a fast scan without it leaves it unknown (0).
    @Test func combineDropsTheEndedCountWhenTheLiveListIsIncomplete() {
        var full = report()
        full.stats.openTasksInEndedSessions = 3
        #expect(Merge.combine(full: full, fast: report(), resolve: { $0 }).stats.openTasksInEndedSessions == 3)
        #expect(Merge.combine(full: full, fast: partial(), resolve: { $0 }).stats.openTasksInEndedSessions == 0)
    }
}

@Suite struct PartialLiveSessionsEmptyTests {
    /// Some sessions read, none with tasks: zero is known (lower bound), unlike an unreadable folder.
    @Test func tasksBadgeAndEmptyTextTellPartialFromNothing() {
        var partial = report(live: [liveRow("A")])
        partial.stats.sessionsDirError = "cannot read 12.json: Permission denied"
        #expect(Summaries.badge(.tasks, partial).label == "0?")
        #expect(Summaries.emptyText(.tasks, partial) == "No open background tasks in the sessions that could be read")
        var none = report()
        none.stats.sessionsDirError = "Permission denied"
        #expect(Summaries.badge(.tasks, none).label == "?")
        #expect(Summaries.emptyText(.tasks, none) == "Can't read live sessions: Permission denied")
        #expect(Summaries.emptyText(.tasks, report()) == "No open background tasks")
    }
}
