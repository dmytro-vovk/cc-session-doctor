import AppKit
import SwiftUI

/// Renders a view to PNG through a real (off-screen) window, so AppKit-backed views such as
/// `Table`, `List` and `NavigationSplitView` draw too (`ImageRenderer` cannot draw them).
@MainActor public enum Snapshot {
    /// `height` nil = the view's fitting height at `width`.
    public static func png<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil, chrome: Bool = false) -> Data? {
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        let size = CGSize(width: width, height: height ?? host.fittingSize.height)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: chrome ? [.titled, .closable, .resizable] : [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        if chrome { window.setContentSize(size) }
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5)) // let tables load their rows
        defer { window.orderOut(nil) }
        // With chrome, capture the whole frame view so the title bar and toolbar are included.
        let target: NSView = chrome ? (host.superview ?? host) : host
        guard let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return nil }
        target.cacheDisplay(in: target.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
