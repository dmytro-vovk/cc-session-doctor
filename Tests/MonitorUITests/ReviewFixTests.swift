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
