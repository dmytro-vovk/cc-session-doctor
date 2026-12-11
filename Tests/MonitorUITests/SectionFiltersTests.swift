import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Each section keeps its own filter text and chip; switching section no longer clears them. A route
/// (a popover link) still clears its own section's filter and sets its chip, so the row it points to shows.
@MainActor @Suite struct SectionFiltersTests {
    let now = 1_796_400_000.0

    func settle(_ host: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
    }

    @Test func switchingSectionKeepsEachSectionsFilterAndChip() {
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now))
        let filters = SectionFilters()
        let host = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .sessions,
                                                      filters: filters).frame(width: 1100, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        settle(host)
        // Typed and picked by hand once the window is up.
        filters.text[.sessions] = "shop"
        filters.chip[.worktrees] = "safe"
        filters.text[.health] = "old"
        filters.chip[.health] = "flagged"
        settle(host)
        store.open(Route(.health, chip: "all"))
        settle(host)
        #expect(filters.text[.sessions] == "shop")
        #expect(filters.chip[.worktrees] == "safe")
        #expect(filters.text[.health] == "") // the route's own section: cleared so its row shows
        #expect(filters.chip[.health] == "all")
        _ = window
    }

    /// A chip that vanished while its section was not shown is dropped when the section shows again,
    /// not kept to come back on its own when the chip reappears.
    @Test func chipThatVanishedMeanwhileIsDroppedOnShow() {
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now))
        let filters = SectionFilters()
        let host = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .health,
                                                      filters: filters).frame(width: 1100, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        settle(host)
        store.windowShown = false
        settle(host)
        filters.chip[.health] = "no-such-chip" // picked earlier; gone from the rows by now
        store.windowShown = true // the section shows again
        settle(host)
        #expect(filters.chip[.health] == "all")
        _ = window
    }
}
