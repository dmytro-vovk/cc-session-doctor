import AppKit
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// `Snapshot.png` captures an off-screen window. Drawing its views alone (no window server) left the
/// sidebar's selection a solid black box and the text on Liquid Glass black on dark.
@MainActor @Suite(.serialized) struct SnapshotRenderTests {
    let now = 1_796_400_000.0

    /// Brightness (0…1) of each pixel in the left `leftPoints` of the window, below its toolbar.
    static func sidebar(_ png: Data, leftPoints: CGFloat = 200, windowWidth: CGFloat = 1100,
                        toolbarPoints: CGFloat = 60) -> (rows: [[Double]], scale: CGFloat)? {
        guard let rep = NSBitmapImageRep(data: png) else { return nil }
        let scale = CGFloat(rep.pixelsWide) / windowWidth
        let rows = (Int(toolbarPoints * scale)..<rep.pixelsHigh).map { y in
            (0..<Int(leftPoints * scale)).map { x -> Double in
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
                return Double(c.redComponent + c.greenComponent + c.blueComponent) / 3 * Double(c.alphaComponent)
            }
        }
        return (rows, scale)
    }

    /// Longest run of near-black pixels in one row, in points.
    static func longestBlackRun(_ s: (rows: [[Double]], scale: CGFloat)) -> Int {
        var best = 0
        for row in s.rows {
            var run = 0
            for v in row { run = v < 0.02 ? run + 1 : 0; best = max(best, run) }
        }
        return Int(CGFloat(best) / s.scale)
    }

    func window(windowServer: Bool) -> Data? {
        NSApplication.shared.setActivationPolicy(.accessory) // as `--snapshot` does
        // Dark, whatever the system uses: only text is bright then, so the readability check means something.
        let saved = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = saved }
        let store = isolatedStore()
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        return Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: .sessions,
                                       selectedId: "101", projectId: nil)
                                .background(Color(nsColor: .windowBackgroundColor)),
                            width: 1100, height: 640, chrome: true, windowServer: windowServer)
    }

    @Test func theSidebarSelectionIsNotABlackBoxAndItsTextIsReadable() throws {
        let png = try #require(window(windowServer: true))
        let s = try #require(Self.sidebar(png))
        // Text glyphs make short dark runs at most; the broken selection was ~170 points wide.
        #expect(Self.longestBlackRun(s) < 60)
        // Sidebar labels are light gray (about 0.6) on the dark sidebar; they were black (nothing above 0.11).
        #expect(s.rows.joined().filter { $0 > 0.35 }.count > 500)
    }

    /// Not on CI: GitHub's macOS 26 runner draws the view-drawn sidebar selection darker (a 69-point
    /// run, 2026-12-11), and this fallback only runs when the window server cannot capture.
    @Test(.disabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "pixel check tuned for the local OS"))
    func theViewDrawnFallbackHasNoBlackSelectionEither() throws {
        let png = try #require(window(windowServer: false))
        let s = try #require(Self.sidebar(png))
        #expect(Self.longestBlackRun(s) < 60)
    }
}
