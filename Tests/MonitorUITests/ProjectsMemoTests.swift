import AppKit
import SwiftUI
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// While Projects is shown, every refresh (and every tick, expand or minute) re-ran the whole page:
/// the project list twice (sidebar and toolbar), the header twice, the rows and the removables. The store
/// now builds each once per change of what they are built from, and keeps the old arrays when a rebuild
/// comes out equal, so SwiftUI compares them by pointer instead of row by row.
@MainActor @Suite struct ProjectsMemoTests {
    let now = 1_796_400_000.0

    func loaded() -> (Store, String) {
        let store = isolatedStore()
        let inv = SampleProjects.inventory(now: now)
        store.show(SampleReports.attention(now: now), inventory: inv)
        return (store, inv.projects.first { $0.name == "shop" }!.id)
    }

    func same<T>(_ a: [T], _ b: [T]) -> Bool {
        !a.isEmpty && a.withUnsafeBufferPointer { $0.baseAddress } == b.withUnsafeBufferPointer { $0.baseAddress }
    }

    @Test func nothingChangedNothingRebuilt() throws {
        let (store, id) = loaded()
        let l1 = try #require(store.projectList()), l2 = try #require(store.projectList())
        let p1 = try #require(store.projectPage(id, now: now)), p2 = try #require(store.projectPage(id, now: now))
        _ = store.projectHeader(id); _ = store.projectHeader(id)
        #expect(store.projectsBuilds == .init(list: 1, header: 1, page: 1))
        #expect(same(l1, l2))
        #expect(same(p1.rows, p2.rows))
    }

    @Test func rebuildThatComesOutEqualKeepsTheOldArrays() throws {
        let (store, id) = loaded()
        let l1 = try #require(store.projectList())
        let p1 = try #require(store.projectPage(id, now: now))
        store.show(SampleReports.attention(now: now)) // a refresh with nothing new
        let l2 = try #require(store.projectList())
        let p2 = try #require(store.projectPage(id, now: now))
        #expect(store.projectsBuilds == .init(list: 2, header: 0, page: 2))
        #expect(same(l1, l2))
        #expect(same(p1.rows, p2.rows))
    }

    @Test func changedDataGivesFreshRows() throws {
        let (store, id) = loaded()
        _ = store.projectList(); _ = store.projectPage(id, now: now); _ = store.projectHeader(id)
        let r = SampleReports.clear(now: now)
        store.show(r)
        let inv = try #require(store.inventory)
        #expect(store.projectList() == ProjectRows.list(inv, report: r))
        #expect(store.projectPage(id, now: now)?.rows == ProjectRows.page(id, inv, report: r, now: now))
        #expect(store.projectPage(id, now: now)?.removables == RemovalSelection.removables(id, inv, report: r))
        #expect(store.projectHeader(id)?.summary == ProjectRows.header(id, inv, report: r)?.summary)
        var inv2 = inv
        inv2.projects.removeAll { $0.id == id }
        store.show(r, inventory: inv2) // a full scan: new inventory
        #expect(store.projectList() == ProjectRows.list(inv2, report: r))
        #expect(store.projectPage(id, now: now) == nil)
        #expect(store.projectHeader(id) == nil)
    }

    @Test func newMinuteRebuildsOnlyThePage() throws {
        let (store, id) = loaded()
        _ = store.projectList(); _ = store.projectPage(id, now: now); _ = store.projectHeader(id)
        _ = store.projectList(); _ = store.projectPage(id, now: now + 60); _ = store.projectHeader(id)
        #expect(store.projectsBuilds == .init(list: 1, header: 1, page: 2))
    }

    @Test func windowBuildsEachOnce() {
        let (store, id) = loaded()
        _ = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: .projects, selectedId: nil,
                                    projectId: id), width: 1100, height: 640, chrome: true)
        #expect(store.projectsBuilds == .init(list: 1, header: 1, page: 1))
    }

    func hosted(_ store: Store, _ id: String) -> (NSWindow, NSHostingView<some View>) {
        let host = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .projects,
                                                      selectedId: nil, projectId: id).frame(width: 1100, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        return (window, host)
    }

    func settle(_ host: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
    }

    /// SwiftUI keeps a closed window's views alive and still observing the store: the closed window
    /// rebuilt the Projects page on every refresh, also while only the popover was open.
    @Test func closedWindowBuildsNothingOnRefresh() {
        let (store, id) = loaded()
        let (window, host) = hosted(store, id)
        #expect(store.projectsBuilds == .init(list: 1, header: 1, page: 1)) // shown: built
        store.windowShown = false
        settle(host)
        let before = store.projectsBuilds
        store.show(SampleReports.clear(now: now)) // a refresh while closed
        settle(host)
        #expect(store.projectsBuilds == before)
        store.windowShown = true // reopened: built again
        settle(host)
        #expect(store.projectsBuilds.page == before.page + 1)
        _ = window
    }

    @Test func closingAndOpeningTheWindowSetTheFlag() {
        let (store, id) = loaded()
        let (window, host) = hosted(store, id)
        #expect(store.windowShown)
        window.contentView = NSView() // its views disappear
        settle(host)
        #expect(!store.windowShown)
        window.contentView = host
        settle(host)
        #expect(store.windowShown)
    }

    /// Closing the window drops the page's views; what was ticked or expanded stays with the window.
    @Test func ticksAndExpandedRowsSurviveCloseAndReopen() throws {
        let (store, id) = loaded()
        let page = try #require(store.projectPage(id, now: now))
        let tick = try #require(page.removables.keys.sorted().first)
        let group = try #require(page.rows.first { !$0.children.isEmpty && $0.group != .live })
        let state = ProjectsPageState()
        state.ticked = [tick, "\(id)|gone-since-ticked"] // the second stopped being removable while closed
        state.expanded = [group.id]
        let host = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .projects,
                                                      selectedId: nil, projectId: id, pageState: state)
            .frame(width: 1100, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        settle(host)
        store.windowShown = false
        settle(host)
        store.windowShown = true
        settle(host)
        #expect(state.ticked == [tick])
        #expect(state.expanded == [group.id])
        _ = window
    }

    @Test func detailsUseThePageAlreadyBuilt() throws {
        let (store, id) = loaded()
        let page = try #require(store.projectPage(id, now: now))
        let child = try #require(page.rows.flatMap(\.children).first)
        #expect(store.projectRow(child.id, now: now + 30) == child) // the details pane's clock differs
        #expect(store.projectRow(page.rows[0].id, now: now + 30) == page.rows[0])
        #expect(store.projectsBuilds.page == 1)
        let inv = try #require(store.inventory)
        #expect(ProjectRows.find(child.id, inv, report: store.report, now: now) == child)
    }
}
