import Foundation
import Testing
@testable import SessionMonitorCore

/// Message ids shaped like real ones (`msg_01` + 22 characters).
private func mid(_ i: Int) -> String { "msg_01" + String(format: "%022d", i) }

/// Token usage is kept per message only for the last few ids; older ones are folded into totals,
/// and only a hash of every id is kept to drop repeats (NOTES.md, cache size).
@Suite struct CacheFoldTests {
    /// A message seen again long after it was folded (copied history) is not counted twice.
    @Test func farRepeatIsCountedOnce() throws {
        let d = try TempDir()
        var lines: [[String: Any]] = [userPrompt(0)]
        for i in 0..<40 { lines.append(assistant(Double(i + 1), id: mid(i), input: i + 1, output: 10)) }
        lines.append(assistant(50, id: mid(0), input: 1, output: 10))
        lines.append(assistant(51, id: mid(5), input: 6, output: 10))
        let s = try TranscriptScanner.scan(url: d.writeJSONL("p/S1.jsonl", lines))
        #expect(s.assistantTurns == 40)
        #expect(s.tokens.input == (1...40).reduce(0, +))
        #expect(s.tokens.output == 400)
    }

    /// A streamed message repeats on adjacent lines with growing counts: the last one counts.
    @Test func streamedMessageCountsItsLastUsage() throws {
        let d = try TempDir()
        let s = try TranscriptScanner.scan(url: d.writeJSONL("p/S1.jsonl", [
            userPrompt(0),
            assistant(1, id: mid(1), output: 5), assistant(2, id: mid(1), output: 50),
            assistant(3, id: mid(2), output: 7),
        ]))
        #expect(s.assistantTurns == 2)
        #expect(s.tokens.output == 57)
    }

    /// Maxima and the rebuild count include folded messages.
    @Test func foldedMessagesKeepMaximaAndRebuilds() throws {
        let d = try TempDir()
        var lines: [[String: Any]] = [userPrompt(0)]
        lines.append(assistant(1, id: mid(0), input: 900_000, cacheWrite: 300_000)) // folded long before the end
        lines.append(assistant(2, id: mid(1), cacheWrite: 250_000))
        lines.append(assistant(3, id: mid(2), cacheWrite: 150_000)) // above the floor, below the threshold
        for i in 3..<100 { lines.append(assistant(Double(i + 1), id: mid(i), cacheWrite: 1_000)) }
        let s = try TranscriptScanner.scan(url: d.writeJSONL("p/S1.jsonl", lines))
        #expect(s.maxContextTokens == 1_200_000)
        #expect(s.maxCacheWrite == 300_000)
        #expect(s.cacheRebuilds == 2)
        var low = Thresholds()
        low.cacheRebuildTokens = 120_000
        #expect(try TranscriptScanner.scan(url: d.path("p/S1.jsonl"), thresholds: low).cacheRebuilds == 3)
    }

    /// Reading in two parts with a save and a load in between gives what one read gives.
    @Test func resumedReadMatchesOneRead() throws {
        let d = try TempDir()
        var first: [[String: Any]] = [userPrompt(0)]
        for i in 0..<60 { first.append(assistant(Double(i + 1), id: mid(i), input: i, cacheWrite: i * 5_000)) }
        let f = try d.writeJSONL("p/S1.jsonl", first)
        var e = TranscriptCache.Entry()
        _ = try TranscriptScanner.summarise(url: f, entry: &e, thresholds: Thresholds())
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        e = try PropertyListDecoder().decode(TranscriptCache.Entry.self, from: enc.encode(e))

        // Appended in place (same inode), as Claude Code writes: `TempDir.write` replaces the file.
        var more: [[String: Any]] = []
        for i in 50..<120 { more.append(assistant(Double(i + 100), id: mid(i), input: i, cacheWrite: i * 5_000)) }
        more.append(assistant(300, id: mid(3), input: 3, cacheWrite: 15_000))
        let before = try FileManager.default.attributesOfItem(atPath: f.path)[.size] as! Int
        let h = try FileHandle(forWritingTo: f)
        try h.seekToEnd()
        for m in more {
            try h.write(contentsOf: JSONSerialization.data(withJSONObject: m, options: [.sortedKeys, .withoutEscapingSlashes]))
            try h.write(contentsOf: Data("\n".utf8))
        }
        try h.close()
        let resumed = try TranscriptScanner.summarise(url: f, entry: &e, thresholds: Thresholds())
        #expect(resumed.bytesRead == resumed.bytes - before) // read on from the saved offset
        let once = try TranscriptScanner.scan(url: f)
        #expect(resumed.tokens == once.tokens)
        #expect(resumed.assistantTurns == once.assistantTurns)
        #expect(resumed.assistantTurns == 120)
        #expect(resumed.maxContextTokens == once.maxContextTokens)
        #expect(resumed.cacheRebuilds == once.cacheRebuilds)
    }

    /// Subagent token totals drop far repeats too.
    @Test func subagentFarRepeatIsCountedOnce() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0)])
        var sub: [[String: Any]] = []
        for i in 0..<40 { sub.append(assistant(Double(i + 1), id: mid(i), input: 1, output: 9)) }
        sub.append(assistant(60, id: mid(2), input: 1, output: 9))
        try d.writeJSONL("p/S1/subagents/agent-a.jsonl", sub)
        #expect(try TranscriptScanner.scan(url: f).subagentTokens == 400)
    }

    /// The saved state does not grow by a full id and four counters per message.
    @Test func savedUsageIsSmall() throws {
        let d = try TempDir()
        var lines: [[String: Any]] = [userPrompt(0)]
        for i in 0..<2_000 { lines.append(assistant(Double(i + 1), id: mid(i), input: i)) }
        let f = try d.writeJSONL("p/S1.jsonl", lines)
        var e = TranscriptCache.Entry()
        _ = try TranscriptScanner.summarise(url: f, entry: &e, thresholds: Thresholds())
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        let size = try enc.encode(e.acc).count
        // 2,001 timestamps take 16 KB; an 8-byte hash per id another 16 KB.
        #expect(size < 2_000 * 24, "saved accumulator is \(size) bytes")
    }

    /// Only the last calls are kept to label a background start; real starts come within 4 calls.
    @Test func keptToolCallsAreBounded() throws {
        let d = try TempDir()
        var lines: [[String: Any]] = [userPrompt(0)]
        for i in 0..<1_000 {
            lines.append(assistant(Double(i + 1), id: mid(i), content: [
                ["type": "tool_use", "id": "toolu_\(i)", "name": "Read", "input": ["file_path": "/tmp/x"]],
            ]))
        }
        lines.append(assistant(1_001, id: mid(1_000), content: [bashToolUse("tu-bg", command: "make watch")]))
        for i in 0..<40 {
            lines.append(assistant(Double(1_002 + i), id: mid(1_001 + i), content: [
                ["type": "tool_use", "id": "toolu_x\(i)", "name": "Read", "input": ["file_path": "/tmp/x"]],
            ]))
        }
        lines.append(bgResult(1_100, toolUseId: "tu-bg", taskId: "b1"))
        let f = try d.writeJSONL("p/S1.jsonl", lines)
        var e = TranscriptCache.Entry()
        let s = try TranscriptScanner.summarise(url: f, entry: &e, thresholds: Thresholds())
        #expect(e.acc.tracker.toolUses.count <= 64)
        #expect(s.backgroundTasks.first?.label == "make watch")
        #expect(s.backgroundTasks.first?.tool == "Bash")
    }
}
