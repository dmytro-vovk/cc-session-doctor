import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Opening a project page must not lay out every row: only what is on screen (a long page froze the
/// window for seconds when Projects was clicked).
@MainActor @Suite struct ProjectsPageSpeedTests {
    let now = 1_796_400_000.0

    @Test func longPageLaysOutOnlyWhatIsOnScreen() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].branches += (0..<600).map { n in
            BranchInfo(name: "old/\(n)", tip: String(repeating: "a", count: 40), upstream: nil, upstreamExists: false,
                       merged: true, noOwnCommits: false, notInDefault: nil, checkedOutAt: nil, isDefaultLocal: false,
                       lastCommitAt: now - Double(n) * 3600)
        }
        let store = Store()
        store.show(SampleReports.attention(now: now), inventory: inv)
        let host = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .projects, selectedId: nil,
                                                      projectId: inv.projects[i].id).frame(width: 1100, height: 640))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 640)
        let start = Date()
        host.layoutSubtreeIfNeeded()
        let took = Date().timeIntervalSince(start)
        #expect(took < 0.5, "first layout took \(took) s")
    }
}
