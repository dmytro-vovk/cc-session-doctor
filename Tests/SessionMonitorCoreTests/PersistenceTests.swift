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
        // b1 was closed by the appended notification, and closed tasks' labels are not read.
        #expect(resumed.backgroundTasks.map(\.label) == ["", "echo PENDING_SECRET_def"])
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

@Suite struct LabelMemoResetTests {
    @Test func replacedTranscriptGetsTheNewCommandLabel() throws {
        let d = try TempDir()
        func entries(_ cmd: String) -> [[String: Any]] {
            [userPrompt(0), assistant(1, id: "m1", content: [bashToolUse("tu1", command: cmd)]),
             bgResult(2, toolUseId: "tu1", taskId: "b1")]
        }
        let f = try d.writeJSONL("p/S1.jsonl", entries("make old"))
        let c = TranscriptCache()
        #expect(try c.summary(url: f).backgroundTasks.first?.label == "make old")
        let tmp = try d.writeJSONL("p/x.tmp", entries("make new")) // same offsets, new inode
        _ = try FileManager.default.replaceItemAt(f, withItemAt: tmp)
        #expect(try c.summary(url: f).backgroundTasks.first?.label == "make new")
    }
}

@Suite struct SavedStatusTests {
    @Test func freeFormNotificationStatusIsNotSavedVerbatim() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0), assistant(1, id: "m1", content: [bashToolUse("tu1", command: "x")]),
            bgResult(2, toolUseId: "tu1", taskId: "b1"),
            notification(3, taskId: "b1", status: "pasted SECRET_STATUS_xyz text"),
        ])
        let c = TranscriptCache()
        #expect(try c.summary(url: f).backgroundTasks.first?.endStatus == "other")
        let file = d.path("c.plist")
        try c.save(to: file)
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("SECRET_STATUS_xyz"))
    }

    @Test func ordinaryStatusesAreKept() {
        let n = TranscriptScanner.notifications(in: "<task-notification><task-id>b1</task-id><status>completed</status></task-notification>")
        #expect(n.first?.1 == "completed")
    }
}

@Suite struct CheckoutTests {
    /// A file being scanned stays in the cache (so a save taken meanwhile still has it); a
    /// failed read leaves the old entry in place.
    @Test func entryStaysInCacheWhileAndAfterAFailedRead() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0)])
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try FileManager.default.removeItem(at: f)
        #expect(throws: (any Error).self) { try c.summary(url: f) }
        #expect(c.count == 1)
    }

    @Test func saveLeavesAnExistingDirectoryAlone() throws {
        let d = try TempDir()
        let dir = d.path("shared")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try TranscriptCache().save(to: dir.appendingPathComponent("t.plist"))
        #expect(try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as! Int == 0o755)
        try TranscriptCache().save(to: d.path("new/t.plist"))
        #expect(try FileManager.default.attributesOfItem(atPath: d.path("new").path)[.posixPermissions] as! Int == 0o700)
    }
}

@Suite struct LoadedStatusTests {
    /// A cache saved before statuses were restricted to keywords is cleaned when loaded.
    @Test func freeFormStatusFromAnOlderSaveIsReplacedOnLoad() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [
            userPrompt(0), assistant(1, id: "m1", content: [bashToolUse("tu1", command: "x")]),
            bgResult(2, toolUseId: "tu1", taskId: "b1"),
        ])
        var e = TranscriptCache.Entry()
        _ = try TranscriptScanner.summarise(url: f, entry: &e, thresholds: Thresholds())
        e.acc.tracker.tasks["b1"]?.endStatus = "old SECRET_OLD_status"
        let old = TranscriptCache.SavedFile(version: TranscriptCache.fileVersion, entries: [f.path: e])
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        let file = d.path("c.plist")
        try enc.encode(old).write(to: file)

        let c = TranscriptCache()
        #expect(c.load(from: file))
        #expect(try c.summary(url: f).backgroundTasks.first?.endStatus == "other")
        try c.save(to: file)
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("SECRET_OLD_status"))
    }
}

@Suite struct PruneScopeTests {
    /// Pruning drops only files under the scanned claude dir, so a scan of another dir does
    /// not empty a cache shared with the app.
    @Test func pruningKeepsEntriesFromOtherClaudeDirs() throws {
        let d = try TempDir()
        let a = try d.writeJSONL("a/projects/-r/S1.jsonl", [userPrompt(0)])
        try d.writeJSONL("b/projects/-r/S2.jsonl", [userPrompt(0)])
        let c = TranscriptCache()
        _ = try c.summary(url: a)
        var o = ScanOptions(claudeDir: d.path("b"), projectsDir: nil, days: 14, now: base + 60, includeLeftovers: false)
        o.cache = c
        o.pruneCache = true
        _ = Scanner.run(o)
        #expect(c.count == 2)
        try FileManager.default.removeItem(at: d.path("b/projects/-r/S2.jsonl"))
        _ = Scanner.run(o)
        #expect(c.count == 1)
    }
}

@Suite struct RetainBoundaryTests {
    @Test func rootIsADirectoryNotAStringPrefix() throws {
        let d = try TempDir()
        let a = try d.writeJSONL("claude/projects/-r/S1.jsonl", [userPrompt(0)])
        let b = try d.writeJSONL("claude-other/projects/-r/S2.jsonl", [userPrompt(0)])
        let c = TranscriptCache()
        _ = try c.summary(url: a)
        _ = try c.summary(url: b)
        c.retain(only: [], under: [d.path("claude").path])
        #expect(c.count == 1)
    }
}
