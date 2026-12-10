import Foundation

public struct TerminalApp: Equatable, Identifiable, Sendable {
    public var bundleId: String
    public var name: String
    public var id: String { bundleId }
}

/// Terminal apps "Open in Terminal" can use, and which one it uses.
public enum Terminals {
    /// In the order the first installed one becomes the default.
    public static let known = [
        TerminalApp(bundleId: "com.apple.Terminal", name: "Terminal"),
        TerminalApp(bundleId: "com.googlecode.iterm2", name: "iTerm"),
        TerminalApp(bundleId: "com.mitchellh.ghostty", name: "Ghostty"),
        TerminalApp(bundleId: "dev.warp.Warp-Stable", name: "Warp"),
        TerminalApp(bundleId: "com.github.wez.wezterm", name: "WezTerm"),
        TerminalApp(bundleId: "net.kovidgoyal.kitty", name: "kitty"),
        TerminalApp(bundleId: "org.alacritty", name: "Alacritty"),
    ]
    /// UserDefaults key of the last terminal picked from the button's menu.
    public static let defaultsKey = "terminal.app"

    public static func installed(_ isInstalled: (String) -> Bool) -> [TerminalApp] {
        known.filter { isInstalled($0.bundleId) }
    }

    /// The stored pick while it is installed, else the first installed one.
    public static func preferred(stored: String?, installed: [TerminalApp]) -> TerminalApp? {
        installed.first { $0.bundleId == stored } ?? installed.first
    }
}
