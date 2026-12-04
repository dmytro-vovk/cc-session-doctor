import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// NOTES.md group B, app side.
@Suite struct NotesBUITests {
    @Test func homeItselfIsTilde() {
        #expect(Fmt.path("/Users/me", home: "/Users/me") == "~")
        #expect(Fmt.path("/Users/me/x", home: "/Users/me") == "~/x")
        #expect(Fmt.path("/Users/meme", home: "/Users/me") == "/Users/meme")
    }

    /// The raw sessions error goes into a one-line subtitle: keep it bounded.
    @Test func statusSubtitleBoundsTheError() {
        let long = "cannot read " + String(repeating: "x", count: 500) + ".json: Permission denied"
        var r = report()
        r.stats.sessionsDirError = long
        let none = StatusLine(r)
        #expect((none.subtitle?.count ?? 0) <= StatusLine.maxErrorLength)
        #expect(none.subtitle?.hasSuffix("…") == true)
        r.live = [liveRow("S")]
        let some = StatusLine(r)
        #expect(some.subtitle?.hasPrefix("1 live session · cannot read xxx") == true)
        #expect((some.subtitle?.count ?? 0) <= "1 live session · ".count + StatusLine.maxErrorLength)
        r.stats.sessionsDirError = "short"
        #expect(StatusLine(r).subtitle == "1 live session · short")
    }

    /// A fast scan re-labels worktrees: one that just became blocked moves out of the safe group.
    @Test func relabelKeepsSafeFirst() {
        let l = leftovers([worktree("a", safe: true, size: 300), worktree("b", safe: true, size: 100),
                           worktree("c", safe: false, size: 200)])
        let r = Merge.relabel(l, liveCwds: ["/p/a"], resolve: { $0 })
        #expect(r.worktrees.map(\.path) == ["/p/b", "/p/a", "/p/c"])
    }

    /// A full scan that could not read the sessions folder has no ended-session task count; once a fast
    /// scan reads it again, a full scan is due at once (but not more than once a minute).
    @Test func fullScanAfterSessionsRecover() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(Store.fullAfterRecovery(fullHadError: true, fastHasError: false,
                                        lastFullScan: now.addingTimeInterval(-61), now: now))
        #expect(!Store.fullAfterRecovery(fullHadError: true, fastHasError: false,
                                         lastFullScan: now.addingTimeInterval(-30), now: now))
        #expect(!Store.fullAfterRecovery(fullHadError: true, fastHasError: true,
                                         lastFullScan: now.addingTimeInterval(-600), now: now))
        #expect(!Store.fullAfterRecovery(fullHadError: false, fastHasError: false,
                                         lastFullScan: now.addingTimeInterval(-600), now: now))
        #expect(!Store.fullAfterRecovery(fullHadError: true, fastHasError: false, lastFullScan: nil, now: now))
    }

    /// A reveal that worked clears an earlier "No longer exists" note.
    @Test func successfulRevealClearsTheNote() {
        let a = RowAction.reveal("Reveal in Finder", path: "/p")
        let failed = ActionNote.after(a, ok: false, section: .worktrees, rowId: "w", current: nil)
        #expect(failed?.text == "No longer exists")
        #expect(ActionNote.after(a, ok: true, section: .worktrees, rowId: "w", current: failed) == nil)
        #expect(ActionNote.after(.copy("Copy path", text: "/p"), ok: true, section: .worktrees, rowId: "w",
                                 current: failed)?.text == "Copied")
    }

    /// Only that action's own note goes: "Copied" under another action keeps its full 3 s.
    @Test func successfulActionLeavesOtherNotes() {
        let reveal = RowAction.reveal("Reveal in Finder", path: "/p")
        let copied = ActionNote.after(.copy("Copy path", text: "/p"), ok: true, section: .worktrees, rowId: "w",
                                      current: nil)
        #expect(ActionNote.after(reveal, ok: true, section: .worktrees, rowId: "w", current: copied) == copied)
        let otherRow = ActionNote.after(reveal, ok: false, section: .worktrees, rowId: "x", current: nil)
        #expect(ActionNote.after(reveal, ok: true, section: .worktrees, rowId: "w", current: otherRow) == otherRow)
    }

    @Test func unknownWorktreeSizeReadsAsQuestionMark() {
        var w = worktree("a", safe: true)
        w.sizeBytes = nil
        let row = Rows.worktrees(report(leftovers: leftovers([w])))[0]
        #expect(row.sizeText == "?")
        // Last whichever way the Size column is sorted.
        let rows = Rows.worktrees(report(leftovers: leftovers([w, worktree("b", safe: true, size: 0)])))
        for order in [SortOrder.forward, .reverse] {
            #expect(rows.sorted(using: ColumnComparator<WorktreeRow>(.size, order: order)).map(\.id) == ["/p/b", "/p/a"])
        }
    }
}
