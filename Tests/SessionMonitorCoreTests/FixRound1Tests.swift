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

@Suite struct R6KillStubbornChildTests {
    @Test func childIgnoringSigtermIsKilledAfterTimeout() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("r6-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("pid").path
        // `exec` keeps the same pid, so the pid we record is the child Process launched.
        let script = "echo $$ > '\(pidFile)'; trap '' TERM; exec /bin/sh -c 'trap \"\" TERM; while :; do sleep 1; done'"
        let t0 = Date()
        let r = Run.out("/bin/sh", ["-c", script], timeout: 0.5)
        #expect(r == nil)
        #expect(Date().timeIntervalSince(t0) < 4)
        let pid = try #require(Int32(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        // Gone (reaped by Process) shortly after return.
        var gone = false
        for _ in 0..<20 {
            if kill(pid, 0) != 0, errno == ESRCH { gone = true; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if !gone { kill(pid, SIGKILL) } // test cleanup of our own child
        #expect(gone)
    }
}

@Suite struct R8ShrunkSubagentTests {
    @Test func truncatedSubagentMakesItDirty() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [assistant(0, id: "m1", input: 1, output: 1)])
        let sub = try d.writeJSONL("p/S1/subagents/a1.jsonl", [assistant(1, id: "x1", input: 10, output: 40)])
        let file = d.path("cache/t.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try c.save(to: file)
        try Data().write(to: sub) // the subagent file shrank to empty: bytes read 0, cursor reset
        _ = try c.summary(url: f)
        #expect(try c.saveIfDirty(to: file))
    }
}
