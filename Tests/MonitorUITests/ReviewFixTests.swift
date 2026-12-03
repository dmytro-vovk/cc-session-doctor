import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct SelectionKeptTests {
    @Test func keptOnlyWhileShown() {
        #expect(Selection.kept("a", shownIds: ["a", "b"]) == "a")
        #expect(Selection.kept("a", shownIds: ["b"]) == nil)
        #expect(Selection.kept("a", shownIds: []) == nil)
        #expect(Selection.kept(nil, shownIds: ["a"]) == nil)
    }
}

@Suite struct ChipActiveTests {
    let chips = [Chip(id: "all", title: "All", count: 3), Chip(id: "x", title: "X", count: 1)]
    @Test func keepsAPresentChip() { #expect(Chip.active("x", in: chips) == "x") }
    @Test func fallsBackToAllWhenChipVanished() { #expect(Chip.active("gone", in: chips) == "all") }
    @Test func noChipsMeansAll() { #expect(Chip.active("x", in: []) == "all") }
}

@Suite struct ActionNoteTests {
    @Test func showsOnlyForItsOwnRowSectionAndAction() {
        let n = ActionNote(section: .tasks, rowId: "r1", actionId: "copy", text: "Copied")
        #expect(n.matches(section: .tasks, rowId: "r1", actionId: "copy"))
        #expect(!n.matches(section: .tasks, rowId: "r2", actionId: "copy"))
        #expect(!n.matches(section: .health, rowId: "r1", actionId: "copy"))
        #expect(!n.matches(section: .tasks, rowId: "r1", actionId: "reveal"))
        #expect(!n.matches(section: .tasks, rowId: nil, actionId: "copy"))
    }
    @Test func eachNoteHasItsOwnToken() {
        let a = ActionNote(section: .tasks, rowId: "r1", actionId: "copy", text: "Copied")
        let b = ActionNote(section: .tasks, rowId: "r1", actionId: "copy", text: "Copied")
        #expect(a.token != b.token)
    }
}

@Suite struct R2TickActionTests {
    let now = Date(timeIntervalSince1970: 10_000)
    @Test func truthTable() {
        func a(_ last: Date?, _ scanning: Bool) -> Store.TickAction {
            Store.tickAction(lastFullScan: last, now: now, fullInterval: 600, fullScanning: scanning)
        }
        #expect(a(nil, false) == .fast)
        #expect(a(nil, true) == .fast)
        #expect(a(now.addingTimeInterval(-599), false) == .fast)
        #expect(a(now.addingTimeInterval(-600), false) == .full)
        #expect(a(now.addingTimeInterval(-9000), false) == .full)
        // Due, but a full scan is already running: keep the fast scans going.
        #expect(a(now.addingTimeInterval(-9000), true) == .fast)
    }
}

@Suite struct R4StaleHealthTests {
    @Test func flagsThatClearedWhileLiveDoNotComeBackAfterExit() {
        var full: Report? = report(live: [liveRow("X")], health: [health("X", live: true, last: 900)], at: 1000)
        // X is still live, now without flags: fast.health is empty.
        _ = Merge.step(full: &full, fast: report(live: [liveRow("X")], at: 2000))
        let after = Merge.step(full: &full, fast: report(at: 2010)) // X gone
        #expect(!after.health.contains { $0.sessionId == "X" })
    }
}

@Suite struct R7ResolverTests {
    @Test func relabelUsesTheInjectedResolver() {
        let w = WorktreeReport(path: "/link/w", repo: "/link", branch: nil, headOnBranch: true,
                               dirtyCount: 0, upstream: nil, ahead: nil, ignoredCount: 0, secretLikeIgnored: [],
                               sizeBytes: 10, ageDays: 1, liveSession: false, blockers: [])
        let l = Leftovers(worktrees: [w], worktreeBytes: 10, safeWorktreeBytes: 10,
                          transcriptFolders: [], goneFolderBytes: 0)
        let map = ["/link/w": "/real/w"]
        let out = Merge.relabel(l, liveCwds: ["/real/w/sub"], resolve: { map[$0] ?? $0 }).worktrees[0]
        #expect(out.liveSession)
        #expect(out.blockers == ["live_session"])
    }

    @Test func stepPassesTheResolverThrough() {
        let w = WorktreeReport(path: "/link/w", repo: "/link", branch: nil, headOnBranch: true,
                               dirtyCount: 0, upstream: nil, ahead: nil, ignoredCount: 0, secretLikeIgnored: [],
                               sizeBytes: 10, ageDays: 1, liveSession: false, blockers: [])
        var full: Report? = report(leftovers: Leftovers(worktrees: [w], worktreeBytes: 10, safeWorktreeBytes: 10,
                                                        transcriptFolders: [], goneFolderBytes: 0))
        var row = liveRow("s"); row.cwd = "/real/w"
        let r = Merge.step(full: &full, fast: report(live: [row]), resolve: { $0 == "/link/w" ? "/real/w" : $0 })
        #expect(r.leftovers!.worktrees[0].blockers == ["live_session"])
    }
}

@Suite struct R3ReplayFastTests {
    @Test func replayOnlyWhenTheFastScanStartedAfterTheFullScan() {
        #expect(Store.fastIsNewer(lastFastSeq: 7, fullSeq: 3))
        #expect(!Store.fastIsNewer(lastFastSeq: 3, fullSeq: 3))
        #expect(!Store.fastIsNewer(lastFastSeq: 2, fullSeq: 3))
        #expect(!Store.fastIsNewer(lastFastSeq: nil, fullSeq: 3))
    }

    @Test func replayingTheNewerFastReportKeepsItsLiveList() {
        let fullReport = report(live: [liveRow("old")], at: 1000)
        let fast = report(live: [liveRow("new")], at: 2000)
        var full: Report? = fullReport
        let merged = Merge.step(full: &full, fast: fast)
        #expect(merged.live.map(\.sessionId) == ["new"])
        #expect(full?.live.map(\.sessionId) == ["old"]) // the base stays the full scan's
    }
}

@Suite struct R2CarryOverTests {
    private func h(_ id: String, last: Double, path: String? = nil, flags: Bool = true) -> SessionHealth {
        var x = health(id, live: false, last: last)
        x.transcriptPath = path
        if !flags { x.flags = [] }
        return x
    }

    @Test func carriesOnlyOldOnlySessionsBornAfterTheScanStarted() {
        let old: Report? = report(health: [h("late", last: 1500, path: "/p/late"), h("early", last: 1500, path: "/p/early")], at: 1000)
        let new = report(health: [], at: 1200)
        let out = Merge.carryOver(oldFull: old, newFull: new, since: 1000, bornAfter: { $0 == "/p/late" })
        #expect(out.health.map(\.sessionId) == ["late"])
    }

    @Test func aSessionTheFullScanReadAndFoundCleanIsNotResurrected() {
        // The full scan saw it (health is only flagged sessions, so it is absent) and its transcript predates the scan.
        let old: Report? = report(health: [h("clean", last: 1500, path: "/p/clean")], at: 1000)
        let out = Merge.carryOver(oldFull: old, newFull: report(at: 1200), since: 1000, bornAfter: { _ in false })
        #expect(out.health.isEmpty)
    }

    @Test func sharedIdKeepsTheNewerEntry() {
        let old: Report? = report(health: [h("s", last: 1600)], at: 1000)
        let out = Merge.carryOver(oldFull: old, newFull: report(health: [h("s", last: 1100)], at: 1200), since: 1000, bornAfter: { _ in false })
        #expect(out.health.map(\.lastActivity) == [1600])
    }

    @Test func sharedIdOlderOldEntryLoses() {
        let old: Report? = report(health: [h("s", last: 1100)], at: 1000)
        let out = Merge.carryOver(oldFull: old, newFull: report(health: [h("s", last: 1600)], at: 1200), since: 1000, bornAfter: { _ in false })
        #expect(out.health.map(\.lastActivity) == [1600])
        let tie = Merge.carryOver(oldFull: report(health: [h("s", last: 5)]), newFull: report(health: [h("s", last: 5)]), since: 0, bornAfter: { _ in false })
        #expect(tie.health.count == 1)
    }

    @Test func noOldFullReturnsTheNewOne() {
        let new = report(health: [health("a", live: false, last: 1)], at: 1)
        #expect(Merge.carryOver(oldFull: nil, newFull: new, since: 0, bornAfter: { _ in true }).health.map(\.sessionId) == ["a"])
    }

    @Test func liveFlagsSortFirst() {
        var l = health("l", live: true, last: 1); l.live = true
        let out = Merge.carryOver(oldFull: report(health: [h("p", last: 9, path: "/x")]), newFull: report(health: [l]), since: 0, bornAfter: { _ in true })
        #expect(out.health.map(\.sessionId) == ["l", "p"])
    }
}

@Suite struct R2ResolvedMapTests {
    @Test func preferredWinsAndFallbackFillsGaps() {
        let m = Store.mergedResolved(preferred: ["/a": "/ra", "/b": "/rb2"], fallback: ["/b": "/rb", "/c": "/rc"])
        #expect(m == ["/a": "/ra", "/b": "/rb2", "/c": "/rc"])
    }
}

@Suite struct R2TranscriptNotFoundTests {
    @Test func liveSessionWithoutATranscriptKeepsItsRetainedHealth() {
        var missing = liveRow("X"); missing.transcriptFound = false
        var full: Report? = report(health: [health("X", live: false, last: 900)], at: 1000)
        _ = Merge.step(full: &full, fast: report(live: [missing], at: 2000))
        #expect(full?.health.map(\.sessionId) == ["X"])
        var found = liveRow("X"); found.transcriptFound = true
        _ = Merge.step(full: &full, fast: report(live: [found], at: 2010))
        #expect(full?.health.isEmpty == true)
    }
}
