import Foundation
import Testing
@testable import MonitorUI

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
