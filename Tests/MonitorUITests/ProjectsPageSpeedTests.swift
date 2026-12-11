import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Opening a project page must lay out only what is on screen, not every row: a long page froze the
/// window for seconds when Projects was clicked. Measured as a ratio (a page 100 times longer must not
/// take many times longer), so the test does not depend on how fast the machine is.
@MainActor @Suite struct ProjectsPageSpeedTests {
    let now = 1_796_400_000.0

    func firstLayout(branches n: Int) -> Double {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].branches += (0..<n).map { k in
            BranchInfo(name: "old/\(k)", tip: String(repeating: "a", count: 40), upstream: nil, upstreamExists: false,
                       merged: true, noOwnCommits: false, notInDefault: nil, checkedOutAt: nil, isDefaultLocal: false,
                       lastCommitAt: now - Double(k) * 3600)
        }
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now), inventory: inv)
        let view = ProjectsView(store: store, selection: .constant(nil), projectId: .constant(inv.projects[i].id), filter: "", now: now)
        let host = NSHostingView(rootView: view.frame(width: 1100, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        let start = Date()
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        return Date().timeIntervalSince(start)
    }

    @Test func longPageLaysOutOnlyWhatIsOnScreen() {
        _ = firstLayout(branches: 6) // warm-up: first SwiftUI use in the process
        let short = (0..<3).map { _ in firstLayout(branches: 6) }.min()!
        let long = (0..<3).map { _ in firstLayout(branches: 600) }.min()!
        #expect(long < short * 4, "6 rows: \(short) s, 600 rows: \(long) s")
    }
}
