import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct B1PidReuseTests {
    @Test func matchesTruthTable() {
        #expect(ProcessProbe.matches(processStart: nil, sessionStartedAt: 100))
        #expect(ProcessProbe.matches(processStart: 100, sessionStartedAt: nil))
        #expect(ProcessProbe.matches(processStart: nil, sessionStartedAt: nil))
        #expect(ProcessProbe.matches(processStart: 100, sessionStartedAt: 100))
        #expect(ProcessProbe.matches(processStart: 90, sessionStartedAt: 100))
        #expect(ProcessProbe.matches(processStart: 160, sessionStartedAt: 100))
        #expect(!ProcessProbe.matches(processStart: 160.5, sessionStartedAt: 100))
    }

    @Test func startTimeOfSelfAndMissing() throws {
        let p = try #require(ProcessProbe.startTime(pid: getpid()))
        #expect(p <= Date().timeIntervalSince1970 + 1)
        #expect(p > Date().timeIntervalSince1970 - 86_400)
        #expect(ProcessProbe.startTime(pid: 999_999) == nil)
    }

    @Test func reusedPidIsNotAlive() throws {
        let p = try #require(ProcessProbe.startTime(pid: getpid()))
        func s(_ started: Double?) -> LiveSession {
            LiveSession(pid: getpid(), sessionId: "S", startedAt: started)
        }
        #expect(!ProcessProbe.isAlive(s(p - 3600)))
        #expect(ProcessProbe.isAlive(s(p + 1)))
        #expect(ProcessProbe.isAlive(s(nil)))
    }
}

@Suite struct B2B3CliTests {
    @Test func parseDays() {
        #expect(CLIArgs.parseDays("14") == 14)
        #expect(CLIArgs.parseDays("0.5") == 0.5)
        #expect(CLIArgs.parseDays("3650") == 3650)
        for bad in ["0", "inf", "nan", "-1", "3651", "abc", "", "-inf", "1e400"] {
            #expect(CLIArgs.parseDays(bad) == nil, "\(bad)")
        }
    }

    @Test func pruneOnlyForTheAppsWindowOrWider() {
        #expect(CLIArgs.shouldPrune(days: 14))
        #expect(CLIArgs.shouldPrune(days: 30))
        #expect(!CLIArgs.shouldPrune(days: 13.9))
        #expect(!CLIArgs.shouldPrune(days: 1))
    }
}

@Suite struct B4LabelTests {
    @Test func onlyOpenTasksGetTheirLabelRead() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            assistant(0, id: "m1", content: [bashToolUse("tu1", command: "closed cmd"), bashToolUse("tu2", command: "open cmd")]),
            bgResult(1, toolUseId: "tu1", taskId: "b1"),
            bgResult(2, toolUseId: "tu2", taskId: "b2"),
            notification(100, taskId: "b1", status: "completed"),
        ])
        var e = TranscriptCache.Entry()
        let s = try TranscriptScanner.summarise(url: f, entry: &e, thresholds: Thresholds())
        let open = try #require(s.backgroundTasks.first { $0.id == "b2" })
        let closed = try #require(s.backgroundTasks.first { $0.id == "b1" })
        #expect(open.isOpen && open.label == "open cmd")
        #expect(!closed.isOpen && closed.label.isEmpty)
        #expect(e.labels.count == 1)
        #expect(e.labels.keys.first?.hasPrefix("b2@") == true)
    }
}

@Suite struct B5DirtyTests {
    func make(_ d: TempDir) throws -> URL {
        try d.writeJSONL("p/S1.jsonl", [userPrompt(0), assistant(1, id: "m1")])
    }

    @Test func savedLoadedAndUnchangedCacheIsNotRewritten() throws {
        let d = try TempDir()
        let f = try make(d)
        let file = d.path("cache/t.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        #expect(try c.saveIfDirty(to: file))
        let m1 = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
        #expect(try !c.saveIfDirty(to: file))

        let loaded = TranscriptCache()
        #expect(loaded.load(from: file))
        _ = try loaded.summary(url: f) // nothing new in the file
        #expect(try !loaded.saveIfDirty(to: file))
        let m2 = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
        #expect(m1 == m2)
    }

    @Test func appendedBytesAndPruningMakeItDirty() throws {
        let d = try TempDir()
        let f = try make(d)
        let file = d.path("cache/t.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try c.save(to: file)
        #expect(try !c.saveIfDirty(to: file))

        let h = try FileHandle(forWritingTo: f)
        try h.seekToEnd()
        try h.write(contentsOf: Data((String(decoding: try JSONSerialization.data(withJSONObject: assistant(5, id: "m2")), as: UTF8.self) + "\n").utf8))
        try h.close()
        _ = try c.summary(url: f)
        #expect(try c.saveIfDirty(to: file))
        #expect(try !c.saveIfDirty(to: file))

        c.retain(only: [f.path]) // keeps it: not dirty
        #expect(try !c.saveIfDirty(to: file))
        c.retain(only: [])
        #expect(try c.saveIfDirty(to: file))
    }
}

@Suite struct SubagentDirtyTests {
    /// A subagent transcript that grew while the main one did not still has to be saved.
    @Test func grownSubagentMakesItDirty() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [assistant(0, id: "m1", input: 1, output: 1)])
        let sub = try d.writeJSONL("p/S1/subagents/a1.jsonl", [assistant(1, id: "x1", input: 10, output: 40)])
        let file = d.path("cache/t.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try c.save(to: file)
        try append(sub, [assistant(2, id: "x2", input: 5, output: 5)])
        _ = try c.summary(url: f)
        #expect(try c.saveIfDirty(to: file))
    }
}

@Suite struct B7BufferedReadTests {
    /// A file with empty lines, short and long lines and an unterminated last line.
    static let text: String = {
        var parts = ["alpha", "", "b", String(repeating: "x", count: 1000), "gamma delta", "", "", "z" + String(repeating: "y", count: 37)]
        parts.append("no-newline-tail")
        return parts.joined(separator: "\n")
    }()

    func collect(_ url: URL, from: Int, chunk: Int) throws -> (lines: [String], offsets: [Int], tail: String?, committed: Int, size: Int) {
        var lines: [String] = [], offsets: [Int] = []
        var tail: String?
        let r = try Lines.read(url, from: from, chunk: chunk, line: { lines.append($0.string); offsets.append($0.offset) },
                               tail: { tail = $0.string })
        return (lines, offsets, tail, r.committed, r.size)
    }

    @Test func readIsIndependentOfChunkSize() throws {
        let d = try TempDir()
        let f = try d.write("f.jsonl", Self.text)
        let bytes = Array(Self.text.utf8)
        for from in [0, 3, 6, 7, 1006] {
            let expected = try collect(f, from: from, chunk: 1 << 20)
            #expect(expected.size == bytes.count)
            for chunk in [1, 2, 7, 16, 64, 999, 1000, 1001, 4096] {
                let got = try collect(f, from: from, chunk: chunk)
                #expect(got.lines == expected.lines && got.offsets == expected.offsets && got.tail == expected.tail
                        && got.committed == expected.committed && got.size == expected.size, "from \(from) chunk \(chunk)")
            }
        }
        let all = try collect(f, from: 0, chunk: 7)
        #expect(all.lines.count == 5) // alpha b xxx.. gamma-delta z.. (empty lines skipped; the tail is separate)
        #expect(all.lines[2].count == 1000)
        #expect(all.offsets[1] == 7) // "b" follows "alpha\n\n"
        #expect(all.tail == "no-newline-tail")
        #expect(all.committed == bytes.count - "no-newline-tail".utf8.count)
        #expect(try collect(f, from: 10_000, chunk: 7).lines.isEmpty)
    }

    @Test func forEachLineAndMaxBytesAndEarlyExitIndependentOfChunk() throws {
        let d = try TempDir()
        let f = try d.write("f.jsonl", Self.text)
        func run(_ chunk: Int, max: Int?) throws -> ([String], Int) {
            var out: [String] = []
            let n = try Lines.forEachLineWhile(f, maxBytes: max, chunk: chunk) { out.append($0.string); return true }
            return (out, n)
        }
        for max in [nil, 3, 5, 6, 700, 1010, 100_000] as [Int?] {
            let expected = try run(1 << 20, max: max)
            for chunk in [1, 7, 64, 1000, 5000] {
                let got = try run(chunk, max: max)
                #expect(got.0 == expected.0 && got.1 == expected.1, "max \(String(describing: max)) chunk \(chunk)")
            }
        }
        #expect(try run(1 << 20, max: 3).0 == ["alp"])
        var seen = 0
        try Lines.forEachLineWhile(f, chunk: 7) { _ in seen += 1; return seen < 2 }
        #expect(seen == 2)
    }

    @Test func lineAtOffsetAcrossChunks() throws {
        let d = try TempDir()
        let f = try d.write("f.jsonl", Self.text)
        for chunk in [1, 7, 64, 5000] {
            #expect(Lines.line(in: f, at: 7, chunk: chunk) { $0.string } == "b")
            #expect(Lines.line(in: f, at: 9, chunk: chunk) { $0.string }?.count == 1000)
            #expect(Lines.line(in: f, at: 9, chunk: chunk) { $0.offset } == 9)
            #expect(Lines.line(in: f, at: Self.text.utf8.count - 4, chunk: chunk) { $0.string } == "tail")
            #expect(Lines.line(in: f, at: Self.text.utf8.count, chunk: chunk) { $0.string } == nil)
        }
    }

    @Test func fileShrinkingMidReadEndsCleanly() throws {
        let d = try TempDir()
        let big = (0..<2000).map { "line-\($0)" }.joined(separator: "\n") + "\n"
        let f = try d.write("f.jsonl", big)
        var count = 0
        let r = try Lines.read(f, from: 0, chunk: 64, line: { _ in
            count += 1
            if count == 3 { truncate(f.path, 10) }
        }, tail: { _ in })
        #expect(count < 2000)
        #expect(r.committed <= r.size && r.size <= big.utf8.count)
        #expect(throws: Error.self) { try Lines.read(d.path("missing"), from: 0, line: { _ in }, tail: { _ in }) }
    }
}

@Suite struct EscapedCwdTests {
    /// A cwd that needs JSON escaping defeats the raw scan; the summary must still have it.
    @Test func escapedCwdIsDecoded() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [["type": "user", "cwd": "/a\"b\\c", "timestamp": "2026-12-01T10:00:00.000Z"]])
        #expect(try TranscriptScanner.scan(url: f).cwd == "/a\"b\\c")
    }
}
