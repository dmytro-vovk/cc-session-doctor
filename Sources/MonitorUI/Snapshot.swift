import AppKit
import SwiftUI

/// Renders a view to PNG through a real (off-screen) window, so AppKit-backed views such as
/// `Table`, `List` and `NavigationSplitView` draw too (`ImageRenderer` cannot draw them).
@MainActor public enum Snapshot {
    /// `height` nil = the view's fitting height at `width`. `windowServer` false forces the
    /// view-drawn fallback (tests).
    public static func png<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil, chrome: Bool = false,
                                    windowServer: Bool = true) -> Data? {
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
        // A whole window carries Liquid Glass and vibrant text, which only the window server
        // composites: ask it for the window's image (a process may capture its own windows).
        if chrome, windowServer, let data = windowServerPNG(window) { return data }
        // With chrome, capture the whole frame view so the title bar and toolbar are included.
        let target: NSView = chrome ? (host.superview ?? host) : host
        drawableOffScreen(target)
        guard let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return nil }
        target.cacheDisplay(in: target.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// `CGWindowListCreateImage` of this one window. The SDK marks it unavailable in favour of
    /// ScreenCaptureKit (which needs the screen-recording permission), but the system still has
    /// it; looked up at run time, and nil when it is gone, so the caller falls back.
    static func windowServerPNG(_ window: NSWindow) -> Data? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        let includingWindow: UInt32 = 1 << 3, ignoreFraming: UInt32 = 1 << 0, bestResolution: UInt32 = 1 << 3
        guard let image = capture(.null, includingWindow, UInt32(window.windowNumber), ignoreFraming | bestResolution)?
            .takeRetainedValue(), image.width > 1, image.height > 1 else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// The view-drawn fallback sees no window server: panels that blend with what is behind the
    /// window would come out black. Blend them within the window, and draw a list's selection
    /// highlight as a plain fill (the window is thrown away afterwards). Text on Liquid Glass still
    /// draws dark here; only the window-server capture gets it right.
    static func drawableOffScreen(_ view: NSView) {
        if let effect = view as? NSVisualEffectView, effect.blendingMode == .behindWindow {
            if effect.material == .selection, let parent = effect.superview {
                var color = NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
                effect.effectiveAppearance.performAsCurrentDrawingAppearance {
                    color = NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
                }
                let fill = NSView(frame: effect.frame)
                fill.wantsLayer = true
                fill.layer?.cornerRadius = 6
                fill.layer?.backgroundColor = color
                parent.addSubview(fill, positioned: .below, relativeTo: effect)
                effect.isHidden = true
            } else {
                effect.blendingMode = .withinWindow
                effect.state = .active
            }
        }
        view.subviews.forEach(drawableOffScreen)
    }
}

/// `--appearance light|dark` for snapshots; without it they follow the system.
@MainActor public enum SnapshotAppearance: String {
    case light, dark

    public var appearance: NSAppearance {
        NSAppearance(named: self == .light ? .aqua : .darkAqua)!
    }

    /// Every window rendered afterwards in this process uses it.
    public func apply() { NSApp.appearance = appearance }
}
