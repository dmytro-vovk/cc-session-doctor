import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct FixRemoval1Tests {
    let fm = FileManager.default

    @Test func taskOutputBehindALinkedSessionDirIsSkipped() throws {
        let d = try TempDir()
        try d.write("tmp/x/LIVE/tasks/b.output", "log")
        try fm.createSymbolicLink(at: d.path("tmp/x/ended"), withDestinationURL: d.path("tmp/x/LIVE"))
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.leftover(kind: .taskOutput, sessionId: "ended", path: d.path("tmp/x/ended/tasks").path)])
        guard case .skipped = r[0].outcome else { Issue.record("expected skipped, got \(r[0].outcome)"); return }
        #expect(trash.moved.isEmpty)
        #expect(exists(d.path("tmp/x/LIVE/tasks/b.output")))
    }

    @Test func taskOutputBehindALinkedFolderIsSkipped() throws {
        let d = try TempDir()
        try d.write("tmp/real/S1/tasks/b.output", "log")
        try fm.createSymbolicLink(at: d.path("tmp/lnk"), withDestinationURL: d.path("tmp/real"))
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.leftover(kind: .taskOutput, sessionId: "S1", path: d.path("tmp/lnk/S1/tasks").path)])
        guard case .skipped = r[0].outcome else { Issue.record("expected skipped, got \(r[0].outcome)"); return }
        #expect(trash.moved.isEmpty)
    }

    @Test func taskOutputWithNothingToMoveIsSkipped() throws {
        let d = try TempDir()
        try fm.createDirectory(at: d.path("tmp/x/S1/tasks"), withIntermediateDirectories: true)
        try d.write("elsewhere/a", "x")
        try fm.createDirectory(at: d.path("tmp/x/S2/tasks"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: d.path("tmp/x/S2/tasks/l"), withDestinationURL: d.path("elsewhere/a"))
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.leftover(kind: .taskOutput, sessionId: "S1", path: d.path("tmp/x/S1/tasks").path),
                                       .leftover(kind: .taskOutput, sessionId: "S2", path: d.path("tmp/x/S2/tasks").path)])
        #expect(r.map(\.outcome) == [.skipped("nothing to move"), .skipped("nothing to move")])
        #expect(trash.moved.isEmpty)
    }

    @Test func dotComponentsAreRefused() throws {
        let d = try TempDir()
        try fm.createDirectory(at: d.path("root/a"), withIntermediateDirectories: true)
        let root = d.path("root").path
        for p in [root + "/a/..", root + "/a/.", root + "/a/../a", root + "/./a"] {
            #expect(RemovalGuard.refusal(p, root: root, kind: .directory) == "is not a plain path", "\(p)")
        }
    }

    @Test func goneFolderWithALinkedJsonlIsNotRemovable() throws {
        let d = try TempDir()
        let gone = d.path("was-here").path
        let target = try d.writeJSONL("elsewhere/S1.jsonl", [userPrompt(0, cwd: gone)])
        try fm.createDirectory(at: d.path("claude/projects/f"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: d.path("claude/projects/f/S1.jsonl"), withDestinationURL: target)
        let f = TranscriptFolders.folder(at: d.path("claude/projects/f"))
        #expect(!f.removableWhole)
        #expect(f.sessions.allSatisfy { $0.cwd == nil })
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.goneFolder(path: d.path("claude/projects/f").path)])
        #expect(r.map(\.outcome) == [.skipped("not every session's folder is known and gone")])
        #expect(trash.moved.isEmpty && exists(target))
    }
}
