import Testing
@testable import MonitorUI

@Suite struct WindowSubtitleTests {
    @Test func joinsSummaryScanAgeAndUpdateTime() {
        #expect(WindowSubtitle.text(summary: "44 · 8.56 GB · 21 safe (4.7 GB)", scanAge: nil, updatedAgo: "9s")
            == "44 · 8.56 GB · 21 safe (4.7 GB) · updated 9s ago")
        #expect(WindowSubtitle.text(summary: "44 worktrees", scanAge: "3m", updatedAgo: "9s")
            == "44 worktrees · as of 3m ago · updated 9s ago")
    }

    @Test func leavesOutWhatIsMissing() {
        #expect(WindowSubtitle.text(summary: nil, scanAge: nil, updatedAgo: "2s") == "updated 2s ago")
        #expect(WindowSubtitle.text(summary: "", scanAge: nil, updatedAgo: nil) == "")
        #expect(WindowSubtitle.text(summary: "4 sessions", scanAge: nil, updatedAgo: nil) == "4 sessions")
    }
}
