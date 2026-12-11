import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct FastScanGateTests {
    @Test func truthTable() {
        for fastRunning in [false, true] {
            for fullScanning in [false, true] {
                for cacheReady in [false, true] {
                    let expected = !fastRunning && (!fullScanning || cacheReady)
                    #expect(Store.canRunFast(fastRunning: fastRunning, fullScanning: fullScanning,
                                             cacheReady: cacheReady) == expected)
                }
            }
        }
    }
}

@Suite struct TimerModeTests {
    @MainActor @Test func timerFiresWhileATrackingMenuIsOpen() {
        // AppKit puts .eventTracking into the common modes of the main run loop; a bare test process
        // has not done that yet.
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
        var fired = 0
        let t = Store.makeTimer(interval: 0.05) { fired += 1 }
        defer { t.invalidate() }
        RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.4))
        #expect(fired > 0)
    }
}

@Suite struct EndedSessionHealthTests {
    @Test func flagsOfASessionStartedAfterTheFullScanSurviveItsExit() {
        var full: Report? = report(at: 1000)
        var x = health("X", live: true, last: 2000)
        x.flags = [HealthFlag(kind: "context_bloat", detail: "big"), HealthFlag(kind: "stuck_task", detail: "t")]
        _ = Merge.step(full: &full, fast: report(live: [liveRow("X")], health: [x], at: 2000))
        let after = Merge.step(full: &full, fast: report(at: 2010)) // X exited, not read any more
        let h = after.health.first { $0.sessionId == "X" }
        #expect(h != nil)
        #expect(h?.live == false)
        #expect(h?.flags.map(\.kind) == ["context_bloat"])
    }
}

@Suite struct CacheSaveTests {
    /// Waits (bounded) for the Store's full scan to finish.
    @MainActor static func fullScan(_ store: Store) async throws {
        store.refreshFull()
        let deadline = Date().addingTimeInterval(10)
        while store.fullScanning, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        try #require(!store.fullScanning)
    }

    @MainActor @Test func aFullScanWithNothingNewDoesNotRewriteTheCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let proj = dir.appendingPathComponent("projects/p")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        let line = "{\"type\":\"user\",\"timestamp\":\"\(ISOTime.format(Date().timeIntervalSince1970))\",\"cwd\":\"/tmp/r\",\"sessionId\":\"S1\",\"message\":{\"role\":\"user\",\"content\":\"hi\"}}\n"
        try Data(line.utf8).write(to: proj.appendingPathComponent("S1.jsonl"))
        let cacheFile = dir.appendingPathComponent("c.plist")
        let store = Store(claudeDir: dir, projectsDir: dir, cacheURL: cacheFile)

        try await Self.fullScan(store)
        #expect(FileManager.default.fileExists(atPath: cacheFile.path))
        // Make the file look old: a rewrite would bring the modification date back to now.
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: cacheFile.path)

        try await Self.fullScan(store)
        let m = try FileManager.default.attributesOfItem(atPath: cacheFile.path)[.modificationDate] as? Date
        #expect(m == old)
    }
}

@Suite struct RelabelRealpathTests {
    func wt(_ path: String) -> WorktreeReport {
        WorktreeReport(path: path, repo: "/r", branch: nil, headOnBranch: true, dirtyCount: 0, upstream: nil,
                       ahead: nil, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: 10, ageDays: 1,
                       liveSession: false, blockers: [])
    }

    func fixture() throws -> (real: URL, link: URL, cleanup: () -> Void) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-relabel-\(UUID().uuidString)")
        let real = base.appendingPathComponent("real/wt")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appendingPathComponent("real"))
        return (real, link.appendingPathComponent("wt"), { try? FileManager.default.removeItem(at: base) })
    }

    func relabelled(worktree: String, cwd: String) -> WorktreeReport {
        let l = Leftovers(worktrees: [wt(worktree)], worktreeBytes: 10, safeWorktreeBytes: 10,
                          transcriptFolders: [], goneFolderBytes: 0)
        return Merge.relabel(l, liveCwds: [cwd]).worktrees[0]
    }

    @Test func worktreeViaSymlinkLiveCwdViaRealPath() throws {
        let f = try fixture(); defer { f.cleanup() }
        #expect(relabelled(worktree: f.link.path, cwd: f.real.path + "/sub").blockers == ["live_session"])
    }

    @Test func worktreeViaRealPathLiveCwdViaSymlink() throws {
        let f = try fixture(); defer { f.cleanup() }
        #expect(relabelled(worktree: f.real.path, cwd: f.link.path).blockers == ["live_session"])
    }
}
