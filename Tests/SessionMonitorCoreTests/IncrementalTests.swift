import Foundation
import Testing
@testable import SessionMonitorCore

func append(_ url: URL, _ entries: [[String: Any]]) throws {
    let text = try entries.map { e -> String in
        let d = try JSONSerialization.data(withJSONObject: e, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: d, as: UTF8.self) + "\n"
    }.joined()
    try appendRaw(url, text)
}

func appendRaw(_ url: URL, _ text: String) throws {
    let h = try FileHandle(forWritingTo: url)
    try h.seekToEnd()
    try h.write(contentsOf: Data(text.utf8))
    try h.close()
}

/// Everything except how many bytes this particular read had to touch.
func comparable(_ s: TranscriptSummary) throws -> NSDictionary {
    var c = s
    c.bytesRead = 0
    let e = JSONEncoder()
    e.outputFormatting = .sortedKeys
    return try JSONSerialization.jsonObject(with: e.encode(c)) as! NSDictionary
}

@Suite struct IncrementalTests {
    @Test func appendedDataGivesSameResultAsFullScanAndReadsOnlyTheNewBytes() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0),
            assistant(1, id: "m1", input: 2, cacheRead: 100, cacheWrite: 300_000, output: 5,
                      content: [bashToolUse("tu1", command: "make e2e")]),
            bgResult(2, toolUseId: "tu1", taskId: "b1", outputPath: "/tmp/b1"),
        ])
        let cache = TranscriptCache()
        let first = try cache.summary(url: f)
        #expect(try comparable(first) == comparable(TranscriptScanner.scan(url: f)))
        #expect(first.backgroundTasks.first?.isOpen == true)

        let before = try FileManager.default.attributesOfItem(atPath: f.path)[.size] as! Int
        try append(f, [
            assistant(3, id: "m1", input: 2, cacheRead: 100, cacheWrite: 300_000, output: 50), // later version of m1
            ["type": "system", "subtype": "compact_boundary", "timestamp": ts(4)],
            notification(5, taskId: "b1", status: "completed"),
            userPrompt(4000), // > 30 min gap: not active time
        ])
        let after = try FileManager.default.attributesOfItem(atPath: f.path)[.size] as! Int
        let second = try cache.summary(url: f)
        #expect(try comparable(second) == comparable(TranscriptScanner.scan(url: f)))
        #expect(second.bytesRead == after - before)
        #expect(second.tokens.output == 50)
        #expect(second.cacheRebuilds == 1)
        #expect(second.compactions == 1)
        #expect(second.backgroundTasks.first?.endStatus == "completed")

        let third = try cache.summary(url: f)
        #expect(third.bytesRead == 0)
        #expect(try comparable(third) == comparable(second))
    }

    @Test func halfWrittenLastLineIsNotCountedTwice() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0)])
        let line = #"{"subtype":"compact_boundary","timestamp":"\#(ts(5))","type":"system"}"#
        let cut = line.index(line.startIndex, offsetBy: 20)
        try appendRaw(f, String(line[..<cut]))
        let cache = TranscriptCache()
        let partial = try cache.summary(url: f)
        #expect(partial.compactions == 0)

        try appendRaw(f, String(line[cut...]) + "\n")
        let full = try cache.summary(url: f)
        #expect(full.compactions == 1)
        #expect(try comparable(full) == comparable(TranscriptScanner.scan(url: f)))

        // A complete last line without a trailing newline is counted, and still only once.
        try appendRaw(f, line)
        #expect(try cache.summary(url: f).compactions == 2)
        try appendRaw(f, "\n")
        let done = try cache.summary(url: f)
        #expect(done.compactions == 2)
        #expect(try comparable(done) == comparable(TranscriptScanner.scan(url: f)))
    }

    @Test func truncatedOrReplacedFileIsRescannedFromTheStart() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0), ["type": "system", "subtype": "compact_boundary", "timestamp": ts(1)],
            ["type": "system", "subtype": "compact_boundary", "timestamp": ts(2)],
        ])
        let cache = TranscriptCache()
        #expect(try cache.summary(url: f).compactions == 2)

        // Shorter content in place (same inode).
        let h = try FileHandle(forWritingTo: f)
        try h.truncate(atOffset: 0)
        try h.close()
        try append(f, [userPrompt(10)])
        let shrunk = try cache.summary(url: f)
        #expect(shrunk.compactions == 0)
        #expect(try comparable(shrunk) == comparable(TranscriptScanner.scan(url: f)))

        // Replaced by a different, longer file (new inode).
        let tmp = try d.writeJSONL("p/new.tmp", [
            userPrompt(0), userPrompt(1), userPrompt(2),
            ["type": "system", "subtype": "compact_boundary", "timestamp": ts(3)],
        ])
        _ = try FileManager.default.replaceItemAt(f, withItemAt: tmp)
        let replaced = try cache.summary(url: f)
        #expect(replaced.compactions == 1)
        #expect(try comparable(replaced) == comparable(TranscriptScanner.scan(url: f)))
    }

    @Test func subagentFilesAreReadIncrementallyToo() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [assistant(0, id: "m1", input: 1, output: 1)])
        let sub = try d.writeJSONL("p/S1/subagents/a1.jsonl", [assistant(1, id: "x1", input: 10, output: 40)])
        let cache = TranscriptCache()
        #expect(try cache.summary(url: f).subagentTokens == 50)
        try append(sub, [assistant(2, id: "x1", input: 10, output: 41), assistant(3, id: "x2", input: 5, output: 5)])
        try d.writeJSONL("p/S1/subagents/a2.jsonl", [assistant(1, id: "y1", input: 1, output: 1)])
        let s = try cache.summary(url: f)
        #expect(s.subagentCount == 2)
        #expect(s.subagentTokens == 51 + 10 + 2)
        #expect(try comparable(s) == comparable(TranscriptScanner.scan(url: f)))
    }

    @Test func scannerWithCacheReportsBytesReadAndSameResults() throws {
        let d = try TempDir()
        let now = base + 3600
        let f = try d.writeJSONL("claude/projects/-tmp-repo/S1.jsonl", [userPrompt(0), assistant(1, id: "m1")])
        var opts = ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: now, includeLeftovers: false)
        opts.cache = TranscriptCache()
        let size = try FileManager.default.attributesOfItem(atPath: f.path)[.size] as! Int
        let r1 = Scanner.run(opts)
        #expect(r1.stats.bytesRead == size)
        let r2 = Scanner.run(opts)
        #expect(r2.stats.bytesRead == 0)
        #expect(r2.stats.bytesScanned == size)
        #expect(r2.stats.transcriptsScanned == 1)
    }
}

@Suite struct BytesStatTests {
    @Test func bytesScannedIncludesSubagentsSoReadNeverExceedsIt() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("claude/projects/-r/S1.jsonl", [userPrompt(0)])
        let sub = try d.writeJSONL("claude/projects/-r/S1/subagents/a.jsonl", [assistant(1, id: "x")])
        let size = { (u: URL) in try FileManager.default.attributesOfItem(atPath: u.path)[.size] as! Int }
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: base + 60,
                                        includeLeftovers: false))
        #expect(r.stats.bytesScanned == (try size(f)) + (try size(sub)))
        #expect(r.stats.bytesRead == r.stats.bytesScanned)
    }
}

@Suite struct ShrinkPastOffsetTests {
    @Test func inPlaceRewriteShorterThanBeforeButPastTheOffsetIsRescanned() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0), ["type": "system", "subtype": "compact_boundary", "timestamp": ts(1)],
        ])
        // Long unterminated tail: committed offset stays at the end of line 2.
        try appendRaw(f, #"{"type":"user","timestamp":"\#(ts(2))","pad":""# + String(repeating: "x", count: 4000))
        let cache = TranscriptCache()
        #expect(try cache.summary(url: f).compactions == 1)

        // Same inode, shorter than before, still longer than the committed offset.
        let h = try FileHandle(forWritingTo: f)
        try h.truncate(atOffset: 0)
        try h.close()
        try append(f, [userPrompt(10), userPrompt(11), userPrompt(12), userPrompt(13), userPrompt(14)])
        let s = try cache.summary(url: f)
        #expect(s.compactions == 0)
        #expect(try comparable(s) == comparable(TranscriptScanner.scan(url: f)))
    }
}
