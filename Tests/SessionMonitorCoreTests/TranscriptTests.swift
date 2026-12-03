import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct TimeTests {
    @Test func parsesFractionalAndWholeSeconds() {
        #expect(ISOTime.parse("2026-12-01T12:00:00.000Z") == base)
        #expect(ISOTime.parse("2026-12-01T12:00:00Z") == base)
        #expect(ISOTime.parse("2026-12-01T12:00:01.500Z") == base + 1.5)
        #expect(ISOTime.parse("2026-12-01T14:00:00+02:00") == base)
        #expect(ISOTime.parse("garbage") == nil)
    }
}

@Suite struct TranscriptTests {
    @Test func tokensDedupedByMessageIdKeepingLast() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0),
            assistant(1, id: "m1", input: 2, cacheRead: 100, cacheWrite: 50, output: 5),
            assistant(2, id: "m1", input: 2, cacheRead: 100, cacheWrite: 50, output: 9), // streamed update of m1
            assistant(3, id: "m2", input: 1, cacheRead: 300_000, cacheWrite: 250_000, output: 7),
        ])
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.sessionId == "S1")
        #expect(s.cwd == "/tmp/repo")
        #expect(s.assistantTurns == 2)
        #expect(s.tokens.output == 9 + 7)
        #expect(s.tokens.cacheRead == 300_100)
        #expect(s.tokens.cacheCreation == 250_050)
        #expect(s.maxContextTokens == 1 + 300_000 + 250_000)
        #expect(s.cacheRebuilds == 1)
    }

    @Test func activeTimeIgnoresGapsOf30MinutesOrMore() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0), userPrompt(600), userPrompt(600 + 1800), userPrompt(600 + 1800 + 60),
        ])
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.activeSeconds == 660)
        #expect(s.firstTimestamp == base)
        #expect(s.lastTimestamp == base + 2460)
    }

    @Test func countsCompactionsAndToleratesBadLines() throws {
        let d = try TempDir()
        let good = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0),
            ["type": "system", "subtype": "compact_boundary", "timestamp": ts(5)],
            ["type": "system", "subtype": "compact_boundary", "timestamp": ts(6)],
        ])
        try (String(contentsOf: good, encoding: .utf8) + "{not json\n\n{\"type\":\"assistant\",\"usage\":")
            .write(to: good, atomically: true, encoding: .utf8)
        let s = try TranscriptScanner.scan(url: good)
        #expect(s.compactions == 2)
    }

    @Test func backgroundTaskClosedByNotificationDedupedAcrossEntryTypes() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            assistant(0, id: "m1", content: [bashToolUse("tu1", command: "make test\nsecond line")]),
            bgResult(1, toolUseId: "tu1", taskId: "b1", outputPath: "/tmp/b1.out"),
            notification(100, taskId: "b1", status: "completed"),
            notification(200, taskId: "b1", status: "failed", kind: "attachment"),
        ])
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.backgroundTasks.count == 1)
        let t = try #require(s.backgroundTasks.first)
        #expect(t.id == "b1")
        #expect(t.label.isEmpty) // closed tasks are never shown, so their label is not read
        #expect(t.tool == "Bash")
        #expect(t.startedAt == base + 1)
        #expect(t.endedAt == base + 100)
        #expect(t.endStatus == "completed")
        #expect(t.outputPath == "/tmp/b1.out")
        #expect(!t.isOpen)
    }

    @Test func killToolCallClosesTaskWithoutNotification() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            assistant(0, id: "m1", content: [bashToolUse("tu1", command: "sleep 999")]),
            bgResult(1, toolUseId: "tu1", taskId: "b1"),
            assistant(50, id: "m2", content: [["type": "tool_use", "id": "tu2", "name": "TaskStop", "input": ["task_id": "b1"]]]),
            assistant(60, id: "m3", content: [bashToolUse("tu3", command: "tail -f x")]),
            bgResult(61, toolUseId: "tu3", taskId: "b2"),
            assistant(70, id: "m4", content: [["type": "tool_use", "id": "tu4", "name": "KillShell", "input": ["shell_id": "b2"]]]),
            assistant(80, id: "m5", content: [bashToolUse("tu5", command: "watch")]),
            bgResult(81, toolUseId: "tu5", taskId: "b3"),
        ])
        let s = try TranscriptScanner.scan(url: f)
        let byId = Dictionary(uniqueKeysWithValues: s.backgroundTasks.map { ($0.id, $0) })
        #expect(byId["b1"]?.endStatus == "kill_requested")
        #expect(byId["b1"]?.endedAt == base + 50)
        #expect(byId["b2"]?.endStatus == "kill_requested")
        #expect(byId["b3"]?.isOpen == true)
        #expect(byId["b3"]?.label == "watch")
    }

    @Test func toolSchemaMentioningTaskStopDoesNotCloseTasks() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            assistant(0, id: "m1", content: [bashToolUse("tu1", command: "x")]),
            bgResult(1, toolUseId: "tu1", taskId: "b1"),
            ["type": "attachment", "timestamp": ts(2),
             "attachment": ["type": "deferred_tools_record",
                            "entries": [["name": "TaskStop", "input_schema": ["properties": ["task_id": ["type": "string"]]]]]]],
            // A notification for an unknown id must not create or close anything.
            notification(3, taskId: "zzz", status: "completed"),
        ])
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.backgroundTasks.count == 1)
        #expect(s.backgroundTasks[0].isOpen)
    }

    @Test func subagentTokensAndCount() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [assistant(0, id: "m1", input: 1, output: 1)])
        try d.writeJSONL("p/S1/subagents/a1.jsonl", [
            assistant(1, id: "x1", input: 10, cacheRead: 20, cacheWrite: 30, output: 40),
            assistant(2, id: "x1", input: 10, cacheRead: 20, cacheWrite: 30, output: 41),
        ])
        try d.writeJSONL("p/S1/subagents/a2.jsonl", [assistant(1, id: "y1", input: 1, output: 1)])
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.subagentCount == 2)
        #expect(s.subagentTokens == 10 + 20 + 30 + 41 + 2)
    }
}
