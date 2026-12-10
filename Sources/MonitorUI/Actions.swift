import AppKit
import Foundation

/// The side effects of rows and the inspector: show a file in Finder, put text on the clipboard. (Removal goes only through the preview sheet and `Store.remove`.)
@MainActor public protocol Actions: AnyObject {
    /// False (and nothing happens) when the path no longer exists.
    func reveal(_ path: String) -> Bool
    func copy(_ text: String)
    /// False (and nothing happens) when the path no longer exists.
    func openInTerminal(_ path: String) -> Bool
}

@MainActor public final class SystemActions: Actions {
    public init() {}

    /// Opens the preferred installed terminal at `path`; false when the folder is gone.
    public func openInTerminal(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let ws = NSWorkspace.shared
        let installed = Terminals.installed { ws.urlForApplication(withBundleIdentifier: $0) != nil }
        guard let app = Terminals.preferred(stored: UserDefaults.standard.string(forKey: Terminals.defaultsKey),
                                            installed: installed),
              let appURL = ws.urlForApplication(withBundleIdentifier: app.bundleId) else { return false }
        ws.open([URL(fileURLWithPath: path, isDirectory: true)], withApplicationAt: appURL,
                configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    public func reveal(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        return true
    }

    public func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension RowAction {
    /// False only when a reveal or shell target is missing.
    @MainActor public func perform(with actions: Actions) -> Bool {
        switch self {
        case let .reveal(_, path): return actions.reveal(path)
        case let .shell(_, path): return actions.openInTerminal(path)
        case let .copy(_, text):
            actions.copy(text)
            return true
        }
    }
}
