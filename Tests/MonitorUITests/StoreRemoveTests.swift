import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// After a cleanup the page kept the removed rows until the next full scan ended (seconds to a minute), and
/// "Select all safe" ticked them again.
@MainActor @Suite struct StoreRemoveTests {
    private func git(_ dir: URL, _ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.email=t@t", "-c", "user.name=t"] + args
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
    }

    @Test func removedRowsAreGoneBeforeTheRescanEnds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-remove-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude"), projects = root.appendingPathComponent("projects")
        let repo = projects.appendingPathComponent("shop")
        for u in [claude, repo] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        try git(repo, "init", "-q", "-b", "main")
        try git(repo, "commit", "-q", "--allow-empty", "-m", "i")
        try git(repo, "checkout", "-q", "-b", "done")
        try git(repo, "commit", "-q", "--allow-empty", "-m", "d")
        try git(repo, "checkout", "-q", "main")
        try git(repo, "merge", "-q", "--ff-only", "done")

        var o = ScanOptions(claudeDir: claude, projectsDir: projects, days: 14, now: Date().timeIntervalSince1970, includeLeftovers: true)
        o.includeProjects = true
        o.tmpRoot = root.appendingPathComponent("tmp")
        let scan = Scanner.scan(o)
        let store = Store(claudeDir: claude, projectsDir: projects, cacheURL: root.appendingPathComponent("cache.json"))
        store.show(scan.report, inventory: scan.inventory)
        let id = try #require(store.inventory?.projects.first { $0.name == "shop" }?.id)
        let rem = try #require(store.projectPage(id, now: o.now)?.removables)
        let safe = RemovalSelection.allSafe(rem)
        #expect(safe == ["\(id)|branch:done"])

        let r = await store.remove(RemovalSelection.items(safe, rem))
        #expect(r.map(\.outcome) == [.removed])
        try #require(store.fullScanning) // the rescan has started and not finished
        let page = try #require(store.projectPage(id, now: o.now))
        #expect(RemovalSelection.allSafe(page.removables).isEmpty)
        #expect(!page.rows.contains { $0.id == "\(id)|branch:done" })
        while store.fullScanning { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.inventory?.projects.first { $0.id == id }?.branches.map(\.name) == ["main"])
    }

    /// A fast scan during the rescan merges onto the last full report: a removed worktree must not come back from it.
    @Test func removedWorktreeStaysOutOfTheReport() throws {
        let store = isolatedStore()
        store.show(SampleReports.attention(now: 1_796_400_000), inventory: SampleProjects.inventory(now: 1_796_400_000))
        let w = try #require(store.report?.leftovers?.worktrees.first { $0.safeToRemove })
        store.drop([RemovalResult(item: .worktree(path: w.path, repo: w.repo), outcome: .removed)])
        #expect(store.report?.leftovers?.worktrees.contains { $0.path == w.path } == false)
        #expect(store.fullReport?.leftovers?.worktrees.contains { $0.path == w.path } == false)
    }
}
