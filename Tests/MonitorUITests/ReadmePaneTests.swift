import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}

/// The details pane shows the selected project's README. It is read off the main actor once per project
/// and per full scan (a new inventory), never on fast refreshes or row selection.
@MainActor @Suite struct ReadmePaneTests {
    let now = 1_796_400_000.0

    func setUp() throws -> (Store, URL, ReadCounter) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("readme-pane-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = isolatedStore()
        let counter = ReadCounter()
        store.readmeLoader = { path in counter.bump(); return Readme.load(inProject: path).map(ReadmeDoc.init) }
        store.show(SampleReports.attention(now: now), inventory: inventory(dir.path))
        return (store, dir, counter)
    }

    func inventory(_ dir: String) -> ProjectInventory {
        ProjectInventory(projects: [
            Project(id: "repo:\(dir)", kind: .repo, name: "x", path: dir),
            Project(id: "gone:/nope", kind: .gone, name: "nope", path: "/nope"),
            Project(id: "norepo", kind: .noRepo, name: "No repo", path: nil),
        ], generatedAt: now)
    }

    func settle(_ store: Store, _ dir: URL) async { await store.readmeTask(forPath: dir.path)?.value }

    @Test func readsOnceThenServesTheCache() async throws {
        let (store, dir, counter) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        try "# Hello\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let id = "repo:\(dir.path)"
        #expect(store.readme(for: id) == .loading)
        await settle(store, dir)
        guard case .loaded(let doc)? = store.readme(for: id) else { Issue.record("not loaded"); return }
        #expect(doc.fileName == "README.md")
        #expect(doc.blocks.count == 1)
        _ = store.readme(for: id); _ = store.readme(for: id)
        store.show(SampleReports.attention(now: now)) // a refresh without a new inventory
        _ = store.readme(for: id)
        await settle(store, dir)
        #expect(counter.count == 1)
    }

    @Test func aProjectWithoutAReadmeIsMissing() async throws {
        let (store, dir, _) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = store.readme(for: "repo:\(dir.path)")
        await settle(store, dir)
        #expect(store.readme(for: "repo:\(dir.path)") == .missing)
    }

    @Test func noRepoGoneAndUnknownProjectsAreNeverRead() throws {
        let (store, dir, counter) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(store.readme(for: "norepo") == nil)
        #expect(store.readme(for: "gone:/nope") == nil)
        #expect(store.readme(for: ProjectRows.goneId) == nil)
        #expect(store.readme(for: "repo:/elsewhere") == nil)
        #expect(counter.count == 0)
    }

    @Test func aNewInventoryRereadsKeepingTheOldTextMeanwhile() async throws {
        let (store, dir, counter) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("README.md"), id = "repo:\(dir.path)"
        try "# One\n".write(to: file, atomically: true, encoding: .utf8)
        _ = store.readme(for: id); await settle(store, dir)
        let first = store.readme(for: id)
        try "# Two\n".write(to: file, atomically: true, encoding: .utf8)
        store.show(SampleReports.attention(now: now), inventory: inventory(dir.path)) // a full scan
        #expect(store.readme(for: id) == first) // no flash back to the summary while re-reading
        await settle(store, dir)
        guard case .loaded(let doc)? = store.readme(for: id), case .heading(_, let t) = doc.blocks.first else {
            Issue.record("not reloaded"); return
        }
        #expect(String(t.characters) == "Two")
        #expect(counter.count == 2)
    }
}
