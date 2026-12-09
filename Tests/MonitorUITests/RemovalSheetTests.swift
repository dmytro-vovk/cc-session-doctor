import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@MainActor @Suite struct RemovalSheetTests {
    let now = 1_796_400_000.0
    let shop = "repo:/Users/me/Projects/shop"

    func request() -> RemovalRequest {
        let inv = SampleProjects.inventory(now: now), report = SampleReports.attention(now: now)
        let rem = RemovalSelection.removables(shop, inv, report: report)
        return RemovalRequest.build(RemovalSelection.allSafe(rem), rem, rows: ProjectRows.page(shop, inv, report: report, now: now),
                                    defaultName: "main")
    }

    @Test func sheetRendersPreviewAndResults() {
        let store = Store()
        let r = request()
        let ignored = IgnoredSummary(top: [.init(path: ".build/", bytes: 400 << 20)], restCount: 2, restBytes: 8 << 10, failed: false)
        let paths = r.items.compactMap { e -> String? in if case .worktree(let p, _) = e.item { return p }; return nil }
        let preview = Snapshot.png(RemovalSheet(store: store, request: r, ignored: Dictionary(uniqueKeysWithValues: paths.map { ($0, ignored) }),
                                                onClose: { _ in }), width: 560, height: 480)
        let done = Snapshot.png(RemovalSheet(store: store, request: r, ignored: [:],
                                             phase: .done(r.items.map { RemovalResult(item: $0.item, outcome: .removed) }),
                                             onClose: { _ in }), width: 560, height: 480)
        #expect((preview?.count ?? 0) > 10_000 && (done?.count ?? 0) > 10_000)
    }

    @Test func windowRendersWithEverythingSafeTicked() {
        let store = Store()
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        let suite = "local.cc-session-monitor.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let png = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: .projects, selectedId: nil,
                                          projectId: shop, tick: "all-safe")
                                   .defaultAppStorage(UserDefaults(suiteName: suite)!), width: 1100, height: 640, chrome: true)
        #expect((png?.count ?? 0) > 10_000)
    }

    @Test func moveWaitsForEveryWorktreesIgnoredFiles() {
        let wts = ["/r/.claude/worktrees/a", "/r/.claude/worktrees/b"]
        let ok = IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: false)
        let bad = IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: true)
        func ready(_ m: [String: IgnoredSummary]) -> Bool { RemovalSheet.ready(worktrees: wts, ignored: m) }
        #expect(!ready([:]))
        #expect(!ready(["/r/.claude/worktrees/a": ok]))
        #expect(!ready(["/r/.claude/worktrees/a": ok, "/r/.claude/worktrees/b": bad]))
        #expect(ready(["/r/.claude/worktrees/a": ok, "/r/.claude/worktrees/b": ok]))
    }

    @Test func removingNothingTouchesNothingAndEndsTheRemovingState() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ccsm-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let store = Store(claudeDir: d, projectsDir: d, cacheURL: d.appendingPathComponent("cache.json"))
        let r = await store.remove([])
        #expect(r.isEmpty && !store.removing)
    }
}
