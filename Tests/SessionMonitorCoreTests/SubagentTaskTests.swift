import Foundation
import Testing
@testable import SessionMonitorCore

/// The result of a background Bash call in a subagent transcript: the id and output path only appear in
/// this sentence (no `toolUseResult.backgroundTaskId`).
func subagentBgResult(_ t: Double, toolUseId: String, taskId: String, outputPath: String = "/tmp/t/x.output",
                      text: String? = nil) -> [String: Any] {
    let body = text ?? "Command running in background with ID: \(taskId). Output is being written to: \(outputPath). You will be notified when it completes." // as written (2026-12)
    return ["type": "user", "timestamp": ts(t), "sessionId": "S1", "isSidechain": true,
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": toolUseId, "content": body]]]]
}

/// Background tasks started by subagents (NOTES.md: not tracked before).
@Suite struct SubagentTaskTests {
    func summary(main: [[String: Any]], sub: [[String: Any]], d: TempDir) throws -> TranscriptSummary {
        let f = try d.writeJSONL("p/S1.jsonl", main)
        try d.writeJSONL("p/S1/subagents/agent-a1.jsonl", sub)
        return try TranscriptScanner.scan(url: f)
    }

    let subStart: [[String: Any]] = [
        assistant(1, id: "s1", content: [bashToolUse("tu9", command: "make test\nsecond line")]),
        subagentBgResult(2, toolUseId: "tu9", taskId: "bsub12345", outputPath: "/tmp/t/bsub12345.output"),
    ]

    @Test func subagentTaskIsTrackedAndMarked() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let s = try summary(main: [userPrompt(0)], sub: subStart, d: d)
        let t = try #require(s.backgroundTasks.first)
        #expect(s.backgroundTasks.count == 1)
        #expect(t.id == "bsub12345" && t.isOpen && t.subagent == true && t.tool == "Bash")
        #expect(t.outputPath == "/tmp/t/bsub12345.output")
        #expect(t.label == "make test") // read back from the subagent file
        #expect(t.startedAt == base + 2)
    }

    @Test func closedByANoticeInTheSubagentFile() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let s = try summary(main: [userPrompt(0)],
                            sub: subStart + [notification(5, taskId: "bsub12345", status: "completed", kind: "attachment")], d: d)
        #expect(s.backgroundTasks.first?.endStatus == "completed")
    }

    /// A notice that reached only the main thread still ends the subagent's task.
    @Test func closedByANoticeInTheMainFileOnly() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let s = try summary(main: [userPrompt(0), notification(7, taskId: "bsub12345", status: "failed")],
                            sub: subStart, d: d)
        let t = try #require(s.backgroundTasks.first)
        #expect(t.endStatus == "failed" && t.endedAt == base + 7)
    }

    /// And the other way round: the main thread's task noticed only inside a subagent.
    @Test func mainTaskClosedByANoticeInASubagentFile() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let s = try summary(main: [userPrompt(0), assistant(1, id: "m1", content: [bashToolUse("tu1", command: "x")]),
                                   bgResult(2, toolUseId: "tu1", taskId: "bmain")],
                            sub: [notification(4, taskId: "bmain", status: "completed", kind: "attachment")], d: d)
        #expect(s.backgroundTasks.map(\.endStatus) == ["completed"])
        #expect(s.backgroundTasks.first?.subagent == nil)
    }

    @Test func killCallInTheSubagentEndsIt() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let kill: [String: Any] = ["type": "tool_use", "id": "tk", "name": "KillShell", "input": ["shell_id": "bsub12345"]]
        let s = try summary(main: [userPrompt(0)], sub: subStart + [assistant(3, id: "s2", content: [kill])], d: d)
        #expect(s.backgroundTasks.first?.endStatus == "kill_requested")
    }

    /// The sentence only starts a task as the result of a call that asked for the background, and only
    /// at the start of that result (a command's output may quote it).
    @Test func quotedSentenceStartsNothing() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        var fg = bashToolUse("tu8", command: "cat log")
        fg["input"] = ["command": "cat log", "run_in_background": false]
        let s = try summary(main: [userPrompt(0)], sub: [
            assistant(1, id: "s1", content: [fg]),
            subagentBgResult(2, toolUseId: "tu8", taskId: "bfake0001"),
            assistant(3, id: "s2", content: [bashToolUse("tu9", command: "make")]),
            subagentBgResult(4, toolUseId: "tu9", taskId: "x",
                             text: "log: Command running in background with ID: bfake0002. Output is being written to: /tmp/o"),
            subagentBgResult(5, toolUseId: "unknown", taskId: "bfake0003"),
        ], d: d)
        #expect(s.backgroundTasks.isEmpty)
    }

    /// Incremental reads and a save/load round trip keep the task and its marker.
    @Test func cacheKeepsSubagentTasks() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0)])
        let sub = try d.writeJSONL("p/S1/subagents/agent-a1.jsonl", subStart)
        let c = TranscriptCache()
        #expect(try c.summary(url: f).backgroundTasks.first?.isOpen == true)
        let file = d.path("c.plist")
        try c.save(to: file)
        let c2 = TranscriptCache()
        #expect(c2.load(from: file))
        let h = try FileHandle(forWritingTo: sub)
        h.seekToEndOfFile()
        let line = try JSONSerialization.data(withJSONObject: notification(9, taskId: "bsub12345", status: "completed",
                                                                          kind: "attachment"), options: [.sortedKeys, .withoutEscapingSlashes])
        h.write(line + Data("\n".utf8))
        try h.close()
        let t = try #require(try c2.summary(url: f).backgroundTasks.first)
        #expect(t.subagent == true)
        #expect(t.endStatus == "completed")
    }

    /// A live session's open subagent task reaches the report, marked; the session's own tasks carry no key.
    @Test func reportMarksSubagentTasks() throws {
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let pid = getpid()
        try d.write("claude/sessions/\(pid).json", #"{"pid":\#(pid),"sessionId":"S1","cwd":"/tmp/repo","status":"busy"}"#)
        try d.writeJSONL("claude/projects/-tmp-repo/S1.jsonl", [
            userPrompt(0), assistant(1, id: "m1", content: [bashToolUse("tu1", command: "own")]),
            bgResult(2, toolUseId: "tu1", taskId: "bmain"),
        ])
        try d.writeJSONL("claude/projects/-tmp-repo/S1/subagents/agent-a1.jsonl", subStart)
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: base + 60,
                                        includeLeftovers: false))
        #expect(Set(r.backgroundTasks.map(\.id)) == ["bmain", "bsub12345"])
        #expect(r.backgroundTasks.first { $0.id == "bsub12345" }?.subagent == true)
        #expect(r.live.first?.openBackgroundTasks == 2)
        let json = String(decoding: try JSONEncoder().encode(r.backgroundTasks.sorted { $0.id < $1.id }), as: UTF8.self)
        #expect(json.components(separatedBy: #""subagent":true"#).count == 2) // once: only the subagent's task
    }
}
