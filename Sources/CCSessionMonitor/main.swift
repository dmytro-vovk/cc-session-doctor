import AppKit
import MonitorUI
import SessionMonitorCore
import SwiftUI

struct CCSessionMonitorApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        // .window keeps the panel live while open (timers, "updated Xs ago").
        .menuBarExtraStyle(.window)
    }
}

/// `CCSessionMonitor --snapshot out.png`: run a full scan and render the panel to a PNG.
@MainActor func snapshot(to path: String) -> Int32 {
    let store = Store()
    let home = FileManager.default.homeDirectoryForCurrentUser
    store.show(Scanner.run(ScanOptions(claudeDir: home.appendingPathComponent(".claude"),
                                       projectsDir: home.appendingPathComponent("Projects"), days: 14,
                                       now: Date().timeIntervalSince1970, includeLeftovers: true)))
    let r = ImageRenderer(content: MenuPanel(store: store, scrolls: false).background(Color(nsColor: .windowBackgroundColor)))
    r.scale = 2
    guard let img = r.nsImage, let tiff = img.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return 1 }
    do { try png.write(to: URL(fileURLWithPath: path)) } catch { return 1 }
    return 0
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    exit(MainActor.assumeIsolated { snapshot(to: args[i + 1]) })
}

// No Dock icon even when run outside the .app bundle (LSUIElement covers the bundle).
NSApplication.shared.setActivationPolicy(.accessory)
CCSessionMonitorApp.main()
