import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@MainActor @Suite struct ProjectsViewTests {
    let now = 1_796_400_000.0

    @Test func rowLookupFindsChildrenToo() {
        let inv = SampleProjects.inventory(now: now)
        let r = SampleReports.attention(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let child = ProjectRows.page(id, inv, report: r, now: now).flatMap(\.children).first!
        #expect(ProjectRows.find(child.id, inv, report: r, now: now)?.id == child.id)
        #expect(ProjectRows.project(ofRow: child.id) == id)
    }

    @Test func storeResolvedPathNeverResolvesOnItsOwn() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d.appendingPathComponent("real"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createSymbolicLink(at: d.appendingPathComponent("alias"), withDestinationURL: d.appendingPathComponent("real"))
        let store = isolatedStore()
        #expect(store.resolvedPath(d.appendingPathComponent("alias").path) == d.appendingPathComponent("alias").path) // not cached: unchanged
    }

    @Test func snapshotRendersTheSection() {
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        let png = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: .projects, selectedId: nil,
                                          projectId: "repo:/Users/me/Projects/shop"), width: 1100, height: 640, chrome: true)
        #expect((png?.count ?? 0) > 10_000)
    }
}
