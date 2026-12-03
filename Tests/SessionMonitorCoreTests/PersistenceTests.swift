import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct PersistenceTests {
    func transcript(_ d: TempDir) throws -> URL {
        try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0),
            assistant(1, id: "m1", cacheWrite: 250_000, content: [bashToolUse("tu1", command: "curl -H 'Authorization: SECRET_TOKEN_abc' x\nline2")]),
            bgResult(2, toolUseId: "tu1", taskId: "b1", outputPath: "/tmp/b1"),
            assistant(3, id: "m2", content: [bashToolUse("tu2", command: "echo PENDING_SECRET_def")]), // result not seen yet
        ])
    }

    @Test func savedCacheResumesAfterRestart() throws {
        let d = try TempDir()
        let f = try transcript(d)
        try d.writeJSONL("p/S1/subagents/a.jsonl", [assistant(1, id: "x1", input: 3, output: 4)])
        let file = d.path("cache/transcripts.plist")

        let first = TranscriptCache()
        _ = try first.summary(url: f)
        try first.save(to: file)

        let restarted = TranscriptCache()
        #expect(restarted.load(from: file))
        let unchanged = try restarted.summary(url: f)
        #expect(unchanged.bytesRead == 0)
        #expect(try comparable(unchanged) == comparable(TranscriptScanner.scan(url: f)))
        #expect(unchanged.backgroundTasks.first?.label == "curl -H 'Authorization: SECRET_TOKEN_abc' x")

        let before = try FileManager.default.attributesOfItem(atPath: f.path)[.size] as! Int
        try append(f, [bgResult(4, toolUseId: "tu2", taskId: "b2"), notification(5, taskId: "b1", status: "completed")])
        let after = try FileManager.default.attributesOfItem(atPath: f.path)[.size] as! Int
        let resumed = try restarted.summary(url: f)
        #expect(resumed.bytesRead == after - before)
        #expect(try comparable(resumed) == comparable(TranscriptScanner.scan(url: f)))
        // The pending tool use from before the restart still labels the task started after it.
        #expect(resumed.backgroundTasks.map(\.label) == ["curl -H 'Authorization: SECRET_TOKEN_abc' x", "echo PENDING_SECRET_def"])
    }

    @Test func savedFileHoldsNoTranscriptContentAndIsPrivate() throws {
        let d = try TempDir()
        let f = try transcript(d)
        let file = d.path("cache/transcripts.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try c.save(to: file)
        let bytes = try Data(contentsOf: file)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("SECRET_TOKEN_abc"))
        #expect(!text.contains("PENDING_SECRET_def"))
        #expect(!text.contains("hello")) // user prompt text
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as! Int
        #expect(perms == 0o600)
    }

    @Test func missingCorruptOrOtherVersionFileGivesEmptyCache() throws {
        let d = try TempDir()
        let c = TranscriptCache()
        #expect(!c.load(from: d.path("nope.plist")))
        try d.write("bad.plist", "not a plist")
        #expect(!c.load(from: d.path("bad.plist")))
        let other = try PropertyListSerialization.data(fromPropertyList: ["version": 999, "entries": [:]],
                                                      format: .binary, options: 0)
        try other.write(to: d.path("other.plist"))
        #expect(!c.load(from: d.path("other.plist")))
        #expect(c.count == 0)
    }

    @Test func labelOfRewrittenTranscriptDegradesToEmptyNotWrongText() throws {
        let d = try TempDir()
        let f = try transcript(d)
        let file = d.path("cache/transcripts.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try c.save(to: file)
        // Same size and inode, different bytes at the remembered offset: the label must not
        // come from some unrelated line.
        let data = try Data(contentsOf: f)
        try Data(repeating: UInt8(ascii: " "), count: data.count - 1).write(to: f)
        try appendRaw(f, "\n")
        let restarted = TranscriptCache()
        #expect(restarted.load(from: file))
        let s = try restarted.summary(url: f)
        #expect(s.backgroundTasks.first?.label == "")
    }
}
