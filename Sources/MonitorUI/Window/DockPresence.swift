import AppKit

/// The app lives in the menu bar; while its window is open it is also a regular app with a Dock icon and
/// a ⌘-Tab entry, so the window can be found again under other windows.
@MainActor public enum DockPresence {
    static func policy(windowOpen: Bool) -> NSApplication.ActivationPolicy { windowOpen ? .regular : .accessory }

    public static func windowOpened() {
        NSApplication.shared.setActivationPolicy(policy(windowOpen: true))
        NSApplication.shared.activate()
    }

    public static func windowClosed() {
        NSApplication.shared.setActivationPolicy(policy(windowOpen: false))
    }
}
