import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct RemoverFileTests {
    let fm = FileManager.default

    @Test func transcriptAndItsFolderGoToTheTrashNothingElse() throws {
        let d = try TempDir()
        let t = try d.writeJSONL("claude/projects/p/S1.jsonl", [userPrompt(0, cwd: d.url.path)])
        try d.write("claude/projects/p/S1/subagents/agent-a.jsonl", "{}\n")
        let other = try d.writeJSONL("claude/projects/p/S2.jsonl", [userPrompt(0, cwd: d.url.path)])
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.transcript(sessionId: "S1", paths: [t.path])])
        #expect(r.map(\.outcome) == [.removed])
        #expect(Set(trash.moved) == [t.path, d.path("claude/projects/p/S1").path])
        #expect(r[0].trashed.map(\.original).count == 2)
        #expect(exists(other))
    }

    @Test func sessionInUseOrUnknownIsSkipped() throws {
        let d = try TempDir()
        let t = try d.writeJSONL("claude/projects/p/S1.jsonl", [userPrompt(0)])
        let trash = try FakeTrash(d)
        let live = RecheckContext(live: LiveState(sessionIds: ["S1"], unknown: false), liveCwds: [], sessionCwds: [])
        let unknown = RecheckContext(live: LiveState(sessionIds: [], unknown: true), liveCwds: [], sessionCwds: [])
        #expect(remover(d, trash, ctx: live).run([.transcript(sessionId: "S1", paths: [t.path])])[0].outcome == .skipped("is in use"))
        #expect(remover(d, trash, ctx: unknown).run([.transcript(sessionId: "S1", paths: [t.path])])[0].outcome
                == .skipped("live sessions could not be read"))
        #expect(trash.moved.isEmpty && exists(t))
    }

    @Test func goneFolderGoesFirstAndItsTranscriptCountsAsDone() throws {
        let d = try TempDir()
        let gone = d.path("was-here").path // parent exists and is searchable: gone, not undetermined
        let t = try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: gone)])
        let trash = try FakeTrash(d)
        let folder = d.path("claude/projects/f").path
        // Given transcript first: `ordered` runs the folder first.
        let r = remover(d, trash).run([.transcript(sessionId: "S1", paths: [t.path]), .goneFolder(path: folder)])
        #expect(r.map(\.item) == [.goneFolder(path: folder), .transcript(sessionId: "S1", paths: [t.path])])
        #expect(r.map(\.outcome) == [.removed, .removed])
        #expect(trash.moved == [folder])
        #expect(r[1].trashed.isEmpty)
    }

    @Test func goneFolderWithOneExistingCwdOrMemoryIsNotRemovedWhole() throws {
        let d = try TempDir()
        try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        try d.writeJSONL("claude/projects/f/S2.jsonl", [userPrompt(0, cwd: d.url.path)]) // exists
        try d.writeJSONL("claude/projects/m/S3.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        try d.write("claude/projects/m/memory/MEMORY.md", "- x\n")
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.goneFolder(path: d.path("claude/projects/f").path),
                                       .goneFolder(path: d.path("claude/projects/m").path)])
        #expect(r.map(\.outcome) == [.skipped("not every session's folder is known and gone"), .skipped("holds a memory folder")])
        #expect(trash.moved.isEmpty)
    }

    @Test func taskOutputMovesRegularFilesOnlyLinksStay() throws {
        let d = try TempDir()
        try d.write("tmp/x/S1/tasks/b1.output", "log")
        try d.write("elsewhere/agent.jsonl", "{}\n")
        try fm.createSymbolicLink(at: d.path("tmp/x/S1/tasks/a1.output"), withDestinationURL: d.path("elsewhere/agent.jsonl"))
        let trash = try FakeTrash(d)
        let tasks = d.path("tmp/x/S1/tasks").path
        let r = remover(d, trash).run([.leftover(kind: .taskOutput, sessionId: "S1", path: tasks)])
        #expect(r[0].outcome == .removed)
        #expect(trash.moved == [d.path("tmp/x/S1/tasks/b1.output").path])
        #expect(!RemovalGuard.isAbsent(d.path("tmp/x/S1/tasks/a1.output").path) && exists(d.path("elsewhere/agent.jsonl")))
    }

    @Test func fileHistoryAndSessionFolderGoWholeLinkedOneIsRefused() throws {
        let d = try TempDir()
        try d.write("claude/file-history/S1/abc@v1", "copy")
        try fm.createDirectory(at: d.path("claude/session-env/S2"), withIntermediateDirectories: true)
        try d.write("elsewhere/keep", "x")
        try fm.createSymbolicLink(at: d.path("claude/file-history/S3"), withDestinationURL: d.path("elsewhere"))
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([
            .leftover(kind: .fileHistory, sessionId: "S1", path: d.path("claude/file-history/S1").path),
            .leftover(kind: .sessionEnv, sessionId: "S2", path: d.path("claude/session-env/S2").path),
            .leftover(kind: .fileHistory, sessionId: "S3", path: d.path("claude/file-history/S3").path),
        ])
        #expect(r.map(\.outcome) == [.removed, .removed, .skipped("is a symbolic link")])
        #expect(exists(d.path("elsewhere/keep")) && !RemovalGuard.isAbsent(d.path("claude/file-history/S3").path))
    }

    @Test func noTrashMeansSkippedAndNothingDeleted() throws {
        let d = try TempDir()
        let t = try d.writeJSONL("claude/projects/p/S1.jsonl", [userPrompt(0)])
        let trash = try FakeTrash(d)
        trash.failing = [t.path]
        let r = remover(d, trash).run([.transcript(sessionId: "S1", paths: [t.path])])
        guard case .skipped(let why) = r[0].outcome else { Issue.record("not skipped: \(r[0].outcome)"); return }
        #expect(why.contains("nothing deleted"))
        #expect(exists(t))
    }

    @Test func everyStepRefusesLinksAndPathsOutsideItsRoot() throws {
        let d = try TempDir()
        try d.write("elsewhere/S1.jsonl", "{}\n")
        try d.write("elsewhere/f/S2.jsonl", "{}\n")
        try d.write("elsewhere/tasks/t.output", "log")
        try FileManager.default.createDirectory(at: d.path("claude/projects/p"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d.path("tmp/x/S3"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.path("claude/projects/p/S1.jsonl"), withDestinationURL: d.path("elsewhere/S1.jsonl"))
        try FileManager.default.createSymbolicLink(at: d.path("claude/projects/lf"), withDestinationURL: d.path("elsewhere/f"))
        try FileManager.default.createSymbolicLink(at: d.path("tmp/x/S3/tasks"), withDestinationURL: d.path("elsewhere/tasks"))
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([
            .transcript(sessionId: "S1", paths: [d.path("claude/projects/p/S1.jsonl").path]),                 // link
            .transcript(sessionId: "S2", paths: [d.path("claude/projects/lf/S2.jsonl").path]),                // behind a linked parent
            .transcript(sessionId: "S4", paths: [d.path("elsewhere/S4.jsonl").path]),                         // outside (and missing)
            .goneFolder(path: d.path("claude/projects/lf").path),                                              // link
            .leftover(kind: .taskOutput, sessionId: "S3", path: d.path("tmp/x/S3/tasks").path),               // link
            .transcript(sessionId: "S5", paths: []),
        ])
        #expect(r.allSatisfy { if case .skipped = $0.outcome { true } else { false } })
        #expect(trash.moved.isEmpty)
        #expect(exists(d.path("elsewhere/S1.jsonl")) && exists(d.path("elsewhere/f/S2.jsonl")) && exists(d.path("elsewhere/tasks/t.output")))
    }

    @Test func folderAndLeftoverOfALiveSessionStay() throws {
        let d = try TempDir()
        try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        try d.write("claude/file-history/S1/abc@v1", "copy")
        let trash = try FakeTrash(d)
        let live = RecheckContext(live: LiveState(sessionIds: ["S1"], unknown: false), liveCwds: [], sessionCwds: [])
        let unknown = RecheckContext(live: LiveState(sessionIds: [], unknown: true), liveCwds: [], sessionCwds: [])
        let items: [RemovalItem] = [.goneFolder(path: d.path("claude/projects/f").path),
                                    .leftover(kind: .fileHistory, sessionId: "S1", path: d.path("claude/file-history/S1").path)]
        #expect(remover(d, trash, ctx: live).run(items).map(\.outcome) == [.skipped("has session S1 in use"), .skipped("is in use")])
        #expect(remover(d, trash, ctx: unknown).run(items).map(\.outcome)
                == [.skipped("live sessions could not be read"), .skipped("live sessions could not be read")])
        #expect(trash.moved.isEmpty)
    }

    @Test func folderListingMatchesInventory() throws {
        let d = try TempDir()
        try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        let root = d.path("claude/projects")
        let inv = TranscriptFolders.inventory(projectsRoot: root, knownCwds: [:])
        #expect(inv == [TranscriptFolders.folder(at: root.appendingPathComponent("f"))])
        #expect(inv.first?.removableWhole == true)
    }
}
