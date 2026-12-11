import AppKit
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// The Worktrees section's expansion is the window's; a route to a worktree opens its project.
@MainActor @Suite struct WorktreeWindowTests {
    let now = 1_796_400_000.0

    func host(_ store: Store, _ e: WorktreeExpansion, select: String? = nil) -> NSWindow {
        let v = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .worktrees,
                                                   selectedId: select, expansion: e).frame(width: 1100, height: 640))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                         backing: .buffered, defer: false)
        w.contentView = v
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        v.layoutSubtreeIfNeeded(); v.displayIfNeeded()
        return w
    }

    @Test func aRouteToAWorktreeOpensItsProject() {
        let store = isolatedStore()
        let report = SampleReports.attention(now: now)
        store.show(report)
        // "admin" has only safe worktrees, so it starts collapsed.
        let target = Rows.worktrees(report).first { $0.projectName == "admin" }!
        let e = WorktreeExpansion()
        let g = WorktreeTree.group(WorktreeGroup.id(repo: target.repo), in: Rows.worktrees(report))!
        #expect(!e.isExpanded(g, filtering: false))
        let w = host(store, e, select: target.id)
        #expect(e.isExpanded(g, filtering: false))
        w.contentView = nil
    }

    @Test func expansionSurvivesCloseAndReopen() {
        let store = isolatedStore()
        let report = SampleReports.attention(now: now)
        store.show(report)
        let rows = Rows.worktrees(report)
        let g = WorktreeTree.group(WorktreeGroup.id(repo: rows.first { $0.projectName == "shop" }!.repo), in: rows)!
        let e = WorktreeExpansion()
        var w = host(store, e)
        e.set(g, expanded: false, filtering: false)
        w.contentView = nil // closing drops the views
        w = host(store, e)
        #expect(!e.isExpanded(g, filtering: false))
        w.contentView = nil
    }
}
