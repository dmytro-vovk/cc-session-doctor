import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct R1FilterDriverTests {
    @Test func parsesDriverNames() {
        let out = "filter.lfs.clean git-lfs clean -- %f\nfilter.lfs.process git-lfs filter-process\nfilter.a.b.smudge x\nfilter.lfs.required true\nfilter..clean y\n"
        #expect(WorktreeInspector.filterDriverNames(fromConfig: out) == ["lfs", "a.b"])
        #expect(WorktreeInspector.filterOverrides(names: ["x"]) == ["-c", "filter.x.clean=", "-c", "filter.x.process="])
    }

    private func sh(_ args: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"; env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        p.environment = env
        try p.run(); p.waitUntilExit()
    }

    @Test func filterCleanDoesNotRunDuringInspect() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("r1-\(UUID().uuidString)")
        let wt = root.appendingPathComponent("proj/.claude/worktrees/w")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pwned = root.appendingPathComponent("PWNED").path
        try sh(["init", "-q"], in: wt)
        try sh(["config", "user.email", "a@b"], in: wt)
        try sh(["config", "user.name", "t"], in: wt)
        try sh(["config", "filter.x.clean", "touch \(pwned); cat"], in: wt)
        try "* filter=x\n".write(to: wt.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        try sh(["-c", "filter.x.clean=cat", "add", "-A"], in: wt)
        try sh(["-c", "filter.x.clean=cat", "commit", "-qm", "c"], in: wt)
        try? FileManager.default.removeItem(atPath: pwned)
        // Stat-dirty without a content change.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(100)],
                                              ofItemAtPath: wt.appendingPathComponent("f.txt").path)
        _ = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(!FileManager.default.fileExists(atPath: pwned))
    }
}
