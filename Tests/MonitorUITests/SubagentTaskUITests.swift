import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct SubagentTaskUITests {
    @Test func subagentTaskIsMarkedInTheTableAndDetails() {
        var own = task("b1", .running)
        var sub = task("b2", .stuck)
        sub.subagent = true
        own.subagent = nil
        let rows = Rows.tasks(report(tasks: [own, sub]), now: 1000)
        let o = rows.first { $0.taskId == "b1" }!, s = rows.first { $0.taskId == "b2" }!
        #expect(o.sessionText == "n" && !o.subagent)
        #expect(s.sessionText == "n · subagent")
        #expect(s.facts.contains { $0.label == "Started by" && $0.value == "a subagent" })
        #expect(!o.facts.contains { $0.label == "Started by" })
        #expect(s.searchText.contains("n · subagent"))
    }
}
