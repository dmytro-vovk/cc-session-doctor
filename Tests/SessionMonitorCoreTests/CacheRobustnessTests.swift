import Foundation
import Testing
@testable import SessionMonitorCore

/// One damaged entry costs a reread of that transcript only, and a save killed halfway does not
/// leave its temporary file behind for good (NOTES.md, cache).
@Suite struct CacheRobustnessTests {
    private func twoTranscripts(_ d: TempDir) throws -> (URL, URL) {
        let a = try d.writeJSONL("p/A.jsonl", [userPrompt(0), assistant(1, id: "a1", input: 5, output: 7)])
        let b = try d.writeJSONL("p/B.jsonl", [userPrompt(0), assistant(1, id: "b1", input: 11, output: 13)])
        return (a, b)
    }

    @Test func oneUndecodableEntryDropsOnlyThatEntry() throws {
        let d = try TempDir()
        let (a, b) = try twoTranscripts(d)
        let file = d.path("cache/transcripts.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: a)
        _ = try c.summary(url: b)
        try c.save(to: file)

        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        var entries = plist["entries"] as! [String: Any]
        entries[b.path] = ["cursor": "not a cursor"]
        plist["entries"] = entries
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file)

        let restarted = TranscriptCache()
        #expect(restarted.load(from: file))
        #expect(restarted.count == 1)
        #expect(try restarted.summary(url: a).bytesRead == 0) // kept: nothing reread
        let rb = try restarted.summary(url: b)
        #expect(rb.bytesRead == rb.bytes) // dropped: read again from the start
        #expect(try comparable(rb) == comparable(TranscriptScanner.scan(url: b)))
    }

    @Test func droppingAnEntryMarksTheCacheForSaving() throws {
        let d = try TempDir()
        let (a, b) = try twoTranscripts(d)
        let file = d.path("cache/transcripts.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: a)
        _ = try c.summary(url: b)
        try c.save(to: file)
        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        var entries = plist["entries"] as! [String: Any]
        entries[a.path] = 42
        plist["entries"] = entries
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file)

        let restarted = TranscriptCache()
        #expect(restarted.load(from: file))
        #expect(try restarted.saveIfDirty(to: file)) // the damaged entry is written out
        #expect(TranscriptCache().load(from: file))
        let clean = TranscriptCache()
        clean.load(from: file)
        #expect(clean.count == 1)
        #expect(try !clean.saveIfDirty(to: file))
    }

    @Test func saveRemovesOnlyItsOwnOldTemporaryFiles() throws {
        let d = try TempDir()
        let dir = d.path("cache")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("transcripts.plist")
        let old = Date().addingTimeInterval(-2 * 3600)
        func make(_ name: String, at date: Date, directory: Bool = false) throws -> URL {
            let u = dir.appendingPathComponent(name)
            if directory {
                try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                try Data("keep".utf8).write(to: u.appendingPathComponent("inside"))
            } else {
                try Data("x".utf8).write(to: u)
            }
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: u.path)
            return u
        }
        let stale = try make(".transcripts.plist.\(UUID().uuidString).tmp", at: old)
        let fresh = try make(".transcripts.plist.\(UUID().uuidString).tmp", at: Date()) // another save in progress
        let notUUID = try make(".transcripts.plist.backup.tmp", at: old)
        let otherName = try make(".other.plist.\(UUID().uuidString).tmp", at: old)
        let folder = try make(".transcripts.plist.\(UUID().uuidString).tmp", at: old, directory: true)
        let outside = d.path("outside.txt")
        try Data("keep".utf8).write(to: outside)
        let link = dir.appendingPathComponent(".transcripts.plist.\(UUID().uuidString).tmp")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        // The link itself old, so only the file-type check keeps it.
        var times = [timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0),
                     timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0)]
        #expect(lutimes(link.path, &times) == 0)

        try TranscriptCache().save(to: file)

        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: stale.path))
        #expect(fm.fileExists(atPath: fresh.path))
        #expect(fm.fileExists(atPath: notUUID.path))
        #expect(fm.fileExists(atPath: otherName.path))
        #expect(fm.fileExists(atPath: folder.appendingPathComponent("inside").path))
        #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(fm.fileExists(atPath: outside.path))
        #expect(fm.fileExists(atPath: file.path))
    }
}
