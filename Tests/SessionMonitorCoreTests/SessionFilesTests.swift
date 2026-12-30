import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct SessionFilesTests {
    @Test func listsFileHistorySessionEnvAndTaskOutputBySession() throws {
        let d = try TempDir()
        try d.write("claude/file-history/S1/abc@v1", String(repeating: "x", count: 5_000))
        try FileManager.default.createDirectory(at: d.path("claude/session-env/S2"), withIntermediateDirectories: true)
        try d.write("tmp/-repo/S3/tasks/b1.output", String(repeating: "y", count: 3_000))
        let l = SessionFiles.list(claudeDir: d.path("claude"), tmpRoot: d.path("tmp"))
        #expect(Set(l.map { "\($0.kind.rawValue):\($0.sessionId)" }) == ["fileHistory:S1", "sessionEnv:S2", "taskOutput:S3"])
        #expect(l.first { $0.kind == .fileHistory }!.bytes >= 5_000)
        #expect(l.first { $0.kind == .taskOutput }!.path.hasSuffix("/S3/tasks"))
    }

    @Test func linksAreNeverCounted() throws {
        let d = try TempDir()
        try d.write("outside/big", String(repeating: "z", count: 50_000))
        try d.write("tmp/-repo/S3/tasks/real.output", "ok")
        try FileManager.default.createSymbolicLink(at: d.path("tmp/-repo/S3/tasks/link.output"), withDestinationURL: d.path("outside/big"))
        // A linked session folder under file-history is skipped entirely.
        try FileManager.default.createDirectory(at: d.path("claude/file-history"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.path("claude/file-history/S9"), withDestinationURL: d.path("outside"))
        let l = SessionFiles.list(claudeDir: d.path("claude"), tmpRoot: d.path("tmp"))
        #expect(l.first { $0.kind == .taskOutput }!.bytes < 50_000)
        #expect(!l.contains { $0.sessionId == "S9" })
    }

    /// Removal moves only the regular files directly in `tasks`. A folder without any was listed as safe,
    /// skipped with "nothing to move", and offered again after every scan.
    @Test func taskFoldersWithNothingToMoveAreNotListed() throws {
        let d = try TempDir()
        try d.write("outside/o", "z")
        let tasks = d.path("tmp/-repo/S1/tasks")
        try d.write("tmp/-repo/S1/tasks/real.output", "ok")
        try FileManager.default.createSymbolicLink(at: tasks.appendingPathComponent("link.output"), withDestinationURL: d.path("outside/o"))
        try FileManager.default.createDirectory(at: d.path("tmp/-repo/S2/tasks"), withIntermediateDirectories: true)
        try d.write("tmp/-repo/S3/tasks/sub/deep.output", "ok") // not directly in `tasks`: removal leaves it
        let list = { SessionFiles.list(claudeDir: d.path("claude"), tmpRoot: d.path("tmp")) }
        let l = list()
        #expect(l.map(\.sessionId) == ["S1"])
        let r = remover(d, try FakeTrash(d)).run(l.map { .leftover(kind: $0.kind, sessionId: $0.sessionId, path: $0.path) })
        #expect(r.map(\.outcome) == [.removed])
        #expect(list().isEmpty)
    }

    @Test func linkedRootsAreNotFollowed() throws {
        let d = try TempDir()
        try d.write("outside/S1/f", "x")
        try d.write("outside-tmp/-repo/S3/tasks/o", "x")
        try FileManager.default.createDirectory(at: d.path("claude"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.path("claude/file-history"), withDestinationURL: d.path("outside"))
        try FileManager.default.createSymbolicLink(at: d.path("claude/session-env"), withDestinationURL: d.path("outside"))
        try FileManager.default.createSymbolicLink(at: d.path("tmp"), withDestinationURL: d.path("outside-tmp"))
        #expect(SessionFiles.list(claudeDir: d.path("claude"), tmpRoot: d.path("tmp")).isEmpty)
    }

    @Test func insideChecksTheResolvedParent() throws {
        let d = try TempDir()
        try d.write("root/a/f", "x")
        try d.write("elsewhere/f", "x")
        try FileManager.default.createSymbolicLink(at: d.path("root/linked"), withDestinationURL: d.path("elsewhere"))
        #expect(SessionFiles.isInside(d.path("root/a/f").path, root: d.path("root").path))
        #expect(!SessionFiles.isInside(d.path("root/linked/f").path, root: d.path("root").path)) // parent leaves the root
        #expect(!SessionFiles.isInside(d.path("root/linked").path, root: d.path("root").path))   // the item is a link
        #expect(!SessionFiles.isInside(d.path("elsewhere/f").path, root: d.path("root").path))
    }
}
