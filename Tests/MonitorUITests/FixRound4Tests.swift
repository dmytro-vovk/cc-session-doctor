import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct R4CombineTests {
    @Test func liveSessionWhoseTranscriptWasNotReadKeepsItsPastHealth() {
        var row = liveRow("X"); row.transcriptFound = false
        let full = report(health: [health("X", live: true, last: 5)])
        let m = Merge.combine(full: full, fast: report(live: [row]))
        #expect(m.health.map(\.sessionId) == ["X"])
    }
}
