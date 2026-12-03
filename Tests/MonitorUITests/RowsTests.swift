import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

func session(_ pid: Int32, _ status: String, age: Double?, context: Int? = nil, name: String? = nil,
             flags: [String] = []) -> LiveSessionReport {
    var s = liveRow("s\(pid)")
    s.pid = pid
    s.name = name ?? "s\(pid)"
    s.status = status
    s.statusAgeSeconds = age
    s.maxContextTokens = context
    s.flags = flags.map { HealthFlag(kind: $0, detail: "\($0) detail") }
    return s
}

@Suite struct SessionRowsTests {
    @Test func defaultOrderIsWaitingBusyIdleThenLongestFirst() {
        let r = report(live: [session(1, "idle", age: 50), session(2, "busy", age: 10), session(3, "waiting", age: 5),
                              session(4, "idle", age: 500), session(5, "waiting", age: 90)])
        let rows = Rows.sessions(r, now: 1000).sorted(using: SessionRow.defaultOrder)
        #expect(rows.map(\.pid) == [5, 3, 2, 4, 1])
        #expect(rows.first?.id == SessionRow.makeId(pid: 5))
    }

    @Test func missingValuesSortLastInBothDirections() {
        let rows = Rows.sessions(report(live: [session(1, "idle", age: nil, context: 10),
                                               session(2, "idle", age: 5, context: nil),
                                               session(3, "idle", age: 9, context: 20)]), now: 1000)
        let up = rows.sorted(using: [ColumnComparator<SessionRow>(.context)])
        let down = rows.sorted(using: [ColumnComparator<SessionRow>(.context, order: .reverse)])
        #expect(up.map(\.pid) == [1, 3, 2])
        #expect(down.map(\.pid) == [3, 1, 2])
    }

    @Test func displayStringsFilterAndFacts() {
        let s = session(7, "waiting", age: 240, context: 966_000, name: "Box", flags: ["context_bloat"])
        let row = Rows.sessions(report(live: [s]), now: 1060)[0]
        #expect(row.forText == "5m")
        #expect(row.contextText == "966K")
        #expect(row.flagsText == "1")
        #expect(row.matches("966k"))
        #expect(row.matches("box"))
        #expect(!row.matches("nothing"))
        #expect(row.matches(""))
        #expect(row.facts.map(\.label) == ["Status", "Status age", "Max context", "Open tasks", "Flags"])
        #expect(row.actions == [.copy("Copy session id", text: "s7")]) // liveRow has no transcript path
    }

    @Test func revealTranscriptWhenThePathIsKnown() {
        var s = session(8, "idle", age: 1)
        s.transcriptPath = "/t/s8.jsonl"
        let row = Rows.sessions(report(live: [s]), now: 1000)[0]
        #expect(row.actions == [.reveal("Reveal transcript", path: "/t/s8.jsonl"), .copy("Copy session id", text: "s8")])
    }
}

@Suite struct TaskRowsTests {
    @Test func idsAreUniqueAcrossSessionsAndOrderIsStuckRunningUnknown() {
        var a = task("b1", .running); a.sessionId = "A"; a.ageSeconds = 10
        var b = task("b1", .stuck); b.sessionId = "B"; b.ageSeconds = 5
        var c = task("b2", .unknown); c.sessionId = "A"; c.ageSeconds = 50
        var d = task("b3", .running); d.sessionId = "A"; d.ageSeconds = 99
        let rows = Rows.tasks(report(tasks: [a, b, c, d]), now: 1000).sorted(using: TaskRow.defaultOrder)
        #expect(rows.map(\.id) == ["B/b1", "A/b3", "A/b1", "A/b2"])
        #expect(Set(rows.map(\.id)).count == 4)
        #expect(TaskRow.makeId(sessionId: "B", taskId: "b1") == "B/b1")
    }

    @Test func commandFallsBackToToolAndOutputActions() {
        var t = task("b1", .stuck)
        t.label = ""
        t.tool = "Agent"
        t.outputPath = "/tmp/o"
        t.outputIdleSeconds = 120
        let row = Rows.tasks(report(tasks: [t]), now: 1000)[0]
        #expect(row.command == "Agent")
        #expect(row.outputIdleText == "2m")
        #expect(row.actions == [.reveal("Reveal output file", path: "/tmp/o"), .copy("Copy task id", text: "b1")])
        #expect(row.facts.first == Fact(label: "Command", value: "Agent"))
    }
}
