import Foundation
import Testing
@testable import SessionMonitorCore

/// Temp-repo helpers; local config only, never the user's global config.
private func gitIn(_ args: [String], _ dir: URL) throws {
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

/// A committed repo at `<root>/proj/.claude/worktrees/w` with `* filter=<driver>`; the f.txt is then made stat-dirty.
private func filteredRepo(driver: String, extra: [(String, String)]) throws -> (root: URL, wt: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("r2-\(UUID().uuidString)")
    let wt = root.appendingPathComponent("proj/.claude/worktrees/w")
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    try gitIn(["init", "-q"], wt)
    try gitIn(["config", "user.email", "a@b"], wt)
    try gitIn(["config", "user.name", "t"], wt)
    try "* filter=\(driver)\n".write(to: wt.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
    try "hi\n".write(to: wt.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
    try gitIn(["add", "-A"], wt)
    try gitIn(["commit", "-qm", "c"], wt)
    for (k, v) in extra { try gitIn(["config", k, v], wt) }
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(100)],
                                          ofItemAtPath: wt.appendingPathComponent("f.txt").path)
    return (root, wt)
}

@Suite struct R2FilterDriverTests {
    @Test func driverNameContainingEqualsIsBlanked() throws {
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent("r2probe-\(UUID().uuidString)").path
        let (root, wt) = try filteredRepo(driver: "foo=bar", extra: [("filter.foo=bar.clean", "touch \(probe); cat")])
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(atPath: probe) }
        _ = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(!FileManager.default.fileExists(atPath: probe))
    }

    @Test func requiredDriverDoesNotMakeStatusFail() throws {
        let (root, wt) = try filteredRepo(driver: "x", extra: [("filter.x.clean", "cat"), ("filter.x.required", "true")])
        defer { try? FileManager.default.removeItem(at: root) }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(!r.blockers.contains("git_error"))
    }

    @Test func gitmodulesMakesItNotSafe() throws {
        let (root, wt) = try filteredRepo(driver: "x", extra: [])
        defer { try? FileManager.default.removeItem(at: root) }
        try "[submodule \"s\"]\n\tpath = s\n\turl = ./nowhere\n".write(to: wt.appendingPathComponent(".gitmodules"), atomically: true, encoding: .utf8)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970)
        #expect(r.blockers.contains("git_error"))
    }
}

@Suite struct R2ParserTests {
    @Test func parsesNames() {
        let out = "filter.lfs.clean\ngit-lfs clean -- %f\0filter.lfs.process\nx\0filter.a.b.smudge\ny\0"
            + "filter.foo=bar.required\ntrue\0filter.My Drv.clean\nz\0filter.lfs.other\nq\0core.x\nfilter.q.clean\0filter..clean\nv\0user.name\nbob\0"
        #expect(WorktreeInspector.filterDriverNames(fromNullConfig: out) == ["lfs", "a.b", "foo=bar", "My Drv"])
    }

    @Test func buildsEnv() {
        let e = WorktreeInspector.filterEnv(names: ["x", "a=b"])
        #expect(e["GIT_CONFIG_COUNT"] == "6")
        #expect(e["GIT_CONFIG_KEY_0"] == "filter.x.clean" && e["GIT_CONFIG_VALUE_0"] == "")
        #expect(e["GIT_CONFIG_KEY_2"] == "filter.x.required" && e["GIT_CONFIG_VALUE_2"] == "false")
        #expect(e["GIT_CONFIG_KEY_3"] == "filter.a=b.clean")
        #expect(WorktreeInspector.filterEnv(names: [])["GIT_CONFIG_COUNT"] == "0")
    }
}

@Suite struct R2CacheVersionTests {
    @Test func aVersion1FileIsNotLoaded() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0)])
        var e = TranscriptCache.Entry()
        _ = try TranscriptScanner.summarise(url: f, entry: &e, thresholds: Thresholds())
        let enc = PropertyListEncoder(); enc.outputFormat = .binary
        let file = d.path("c.plist")
        try enc.encode(TranscriptCache.SavedFile(version: 1, entries: [f.path: e])).write(to: file)
        #expect(!TranscriptCache().load(from: file))
        #expect(TranscriptCache.fileVersion >= 2)
    }
}
