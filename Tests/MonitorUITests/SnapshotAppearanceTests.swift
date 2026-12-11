import AppKit
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// `--snapshot … --appearance light|dark` renders in that appearance whatever the system uses, so the
/// site can show light screenshots to light-mode readers and dark ones to dark-mode readers.
@MainActor @Suite(.serialized) struct SnapshotAppearanceTests {
    let now = 1_796_400_000.0

    @Test func theFlagNamesLightAndDarkOnly() {
        #expect(SnapshotAppearance(rawValue: "light")?.appearance.name == .aqua)
        #expect(SnapshotAppearance(rawValue: "dark")?.appearance.name == .darkAqua)
        #expect(SnapshotAppearance(rawValue: "blue") == nil)
    }

    /// Mean brightness (0…1) of the window's content below the toolbar.
    func brightness(_ appearance: SnapshotAppearance) throws -> Double {
        NSApplication.shared.setActivationPolicy(.accessory) // as `--snapshot` does
        let saved = NSApp.appearance
        appearance.apply()
        defer { NSApp.appearance = saved }
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        let png = try #require(Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: .sessions,
                                                       selectedId: nil, projectId: nil)
                                                .background(Color(nsColor: .windowBackgroundColor)),
                                            width: 1100, height: 640, chrome: true))
        let rep = try #require(NSBitmapImageRep(data: png))
        var sum = 0.0, n = 0
        for y in stride(from: rep.pixelsHigh / 4, to: rep.pixelsHigh, by: 7) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                sum += Double(c.redComponent + c.greenComponent + c.blueComponent) / 3; n += 1
            }
        }
        return sum / Double(max(n, 1))
    }

    @Test func lightRendersALightWindowAndDarkADarkOne() throws {
        #expect(try brightness(.light) > 0.7)
        #expect(try brightness(.dark) < 0.3)
    }
}
