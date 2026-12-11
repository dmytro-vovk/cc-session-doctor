import AppKit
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

    /// Height in points of a snapshot rendered 520 pt wide (the bitmap may be @2x).
    func height(_ png: Data?) -> Double {
        guard let png, let rep = NSBitmapImageRep(data: png) else { return 0 }
        return Double(rep.pixelsHigh) * 520 / Double(rep.pixelsWide)
    }

    func ignoredFor(_ r: RemovalRequest, _ s: IgnoredSummary) -> [String: IgnoredSummary] {
        Dictionary(uniqueKeysWithValues: r.items.compactMap { e -> (String, IgnoredSummary)? in
            if case .worktree(let p, _) = e.item { return (p, s) }
            return nil
        })
    }

    @Test func sheetFitsItsContent() {
        let store = isolatedStore()
        let full = request()
        let ok = IgnoredSummary(top: [.init(path: ".build/", bytes: 400 << 20)], restCount: 2, restBytes: 8 << 10, failed: false)
        var one = full
        one.items = Array(full.items.prefix(1)); one.rows = Array(full.rows.prefix(1))
        let small = height(Snapshot.png(RemovalSheet(store: store, request: one, ignored: ignoredFor(one, ok), onClose: { _ in }), width: 520))
                #expect(small > 100 && small < 330) // one row: no empty gap (the old sheet was a fixed 480)
        var many = full
        many.rows = (0..<40).map { i in var r = full.rows[0]; r.id = "\(i)"; return r }
        let big = height(Snapshot.png(RemovalSheet(store: store, request: many, ignored: ignoredFor(many, ok), onClose: { _ in }), width: 520))
                #expect(big > small && big < Double(RemovalSheet.listCap) + 260) // the list stops at 320 and scrolls
    }

    @Test func sheetRendersEveryPhase() {
        let store = isolatedStore()
        let r = request()
        let removed = r.items.map { RemovalResult(item: $0.item, outcome: .removed, trashed: [TrashedPath(original: "/x/\($0.row)", inTrash: nil)]) }
        var mixed = removed
        mixed[0].outcome = .skipped("moved since the preview")
        mixed[1].outcome = .partial("folder moved; git still lists the worktree")
        for phase: RemovalSheet.Phase in [.preview, .running, .done(removed), .done(mixed)] {
            let png = Snapshot.png(RemovalSheet(store: store, request: r, ignored: [:], phase: phase, onClose: { _ in }), width: 520)
            #expect((png?.count ?? 0) > 10_000)
        }
        // A mixed selection: everything removable on the page, so a branch and a gone folder with its transcripts.
        let inv = SampleProjects.inventory(now: now), report = SampleReports.attention(now: now)
        let rem = RemovalSelection.removables(shop, inv, report: report)
        let all = RemovalRequest.build(Set(rem.keys), rem, rows: ProjectRows.page(shop, inv, report: report, now: now), defaultName: "main")
        #expect(all.items.contains { RemovalText.isBranch($0.item) })
        #expect(all.rows.contains { if case .goneFolder = $0.item { true } else { false } })
        let png = Snapshot.png(RemovalSheet(store: store, request: all, ignored: [:], onClose: { _ in }), width: 520)
        #expect((png?.count ?? 0) > 10_000)
    }

    @Test func finishedListShowsOnlyWhatWasNotDone() {
        let r = request()
        var results = r.items.map { RemovalResult(item: $0.item, outcome: .removed) }
        results[1].outcome = .skipped("has new changes")
        let left = RemovalSheet.notDone(results, rows: r.rows)
        #expect(left.map { $0.row.item } == [results[1].item])
        #expect(left.map { $0.reason } == ["Skipped: has new changes"])
        // A result with no row of its own (a transcript folded into its folder) belongs to that folder: not listed.
        let orphan = RemovalResult(item: .transcript(sessionId: "abcdef0123", paths: ["/c/f/a.jsonl"]), outcome: .skipped("in use"))
        #expect(RemovalSheet.notDone([orphan], rows: r.rows).isEmpty)
        var moved = orphan
        moved.outcome = .partial("its folder stayed"); moved.trashed = [TrashedPath(original: "/c/f/a.jsonl", inTrash: nil)]
        #expect(RemovalSheet.notDone([moved], rows: r.rows).map { $0.row.title } == ["session abcdef01"])
    }

    @Test func windowRendersWithEverythingSafeTicked() {
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        let suite = "dev.dv.ccsessiondoctor.test.\(UUID().uuidString)"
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
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let store = Store(claudeDir: d, projectsDir: d, cacheURL: d.appendingPathComponent("cache.json"))
        let r = await store.remove([])
        #expect(r.isEmpty && !store.removing)
    }
}
