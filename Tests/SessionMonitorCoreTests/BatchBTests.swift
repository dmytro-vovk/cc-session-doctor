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
