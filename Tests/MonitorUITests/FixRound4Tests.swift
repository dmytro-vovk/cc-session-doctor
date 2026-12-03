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

@Suite struct R5CombineTests {
    @Test func unreadLiveSessionKeepsLiveHealthWithStuckTask() {
        var row = liveRow("X"); row.transcriptFound = false
        var h = health("X", live: true, last: 5)
        h.flags.append(HealthFlag(kind: "stuck_task", detail: "t"))
        let m = Merge.combine(full: report(health: [h]), fast: report(live: [row]))
        #expect(m.health.map(\.sessionId) == ["X"])
        #expect(m.health[0].live)
        #expect(m.health[0].flags.contains { $0.kind == "stuck_task" })
    }
}
