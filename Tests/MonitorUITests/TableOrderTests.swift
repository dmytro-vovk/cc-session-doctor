import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Closing the window drops its section's views; the tables' sort orders stay with the window.
/// Switching section still restores each table's default order.
@MainActor @Suite struct TableOrderTests {
    let now = 1_796_400_000.0

    func hosted(_ store: Store, _ orders: TableOrders) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .sessions,
                                                      orders: orders).frame(width: 1100, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        settle(host)
        return (window, host)
    }

    func settle(_ host: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
    }

    /// A sort picked once the window is up (opening it applies its starting section).
    func sortByHand(_ o: TableOrders, _ host: NSView) {
        o.sessions = [ColumnComparator(.session)]
        o.worktrees = [ColumnComparator(.modified)]
        settle(host)
    }

    @Test func sortSurvivesCloseAndReopen() {
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now))
        let orders = TableOrders()
        let (window, host) = hosted(store, orders)
        sortByHand(orders, host)
        store.windowShown = false
        settle(host)
        store.windowShown = true
        settle(host)
        #expect(orders.sessions == [ColumnComparator(.session)])
        #expect(orders.worktrees == [ColumnComparator(.modified)])
        _ = window
    }

    @Test func switchingSectionRestoresDefaultOrders() {
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now))
        let orders = TableOrders()
        let (window, host) = hosted(store, orders)
        sortByHand(orders, host)
        store.open(Route(.tasks))
        settle(host)
        #expect(orders.sessions == SessionRow.defaultOrder)
        #expect(orders.worktrees == WorktreeNode.defaultOrder)
        _ = window
    }
}
