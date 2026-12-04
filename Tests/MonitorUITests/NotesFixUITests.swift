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
