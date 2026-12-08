import AppKit
import MonitorUI
import SessionMonitorCore
import SwiftUI

struct CCSessionMonitorApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        // .window keeps the panel live while open (timers, "updated Xs ago").
        .menuBarExtraStyle(.window)

        Window("Claude sessions", id: "main") {
            MainWindow(store: store, actions: SystemActions())
                // A Dock icon only while the window is open (snapshots never get here).
                .onAppear { DockPresence.windowOpened() }
                .onDisappear { DockPresence.windowClosed() }
        }
        .defaultSize(width: 1100, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

func snapshotUsage() -> Int32 {
    FileHandle.standardError.write(Data("usage: --snapshot out.png --popover attention|clear [--flagged row|hint|hidden] [--safe row|hint|hidden] | --window projects|sessions|tasks|health|worktrees|folders [--project <id>] [--select <row id>] [--width <points>]\n".utf8))
    return 2
}

/// `--snapshot out.png --popover attention|clear` renders the popover from a sample report.
/// `--snapshot out.png --window <section>` renders the window (Task 8).
@MainActor func snapshot(to path: String, args: [String]) -> Int32 {
    func value(_ flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }
    // Snapshots must not touch the real preferences (window.section): use a throwaway suite.
    let suite = "local.cc-session-monitor.snapshot"
    let defaults = UserDefaults(suiteName: suite)!
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let now = Date().timeIntervalSince1970
    let store = Store()
    var data: Data?
    if let state = value("--popover") {
        store.show(state == "clear" ? SampleReports.clear(now: now) : SampleReports.attention(now: now))
        let prefs = AttentionPrefs(flagged: AttentionMode(rawValue: value("--flagged") ?? "hidden") ?? .hidden,
                                   safe: AttentionMode(rawValue: value("--safe") ?? "hidden") ?? .hidden)
        data = Snapshot.png(PopoverView(store: store, prefsOverride: prefs)
                                .defaultAppStorage(defaults)
                                .background(Color(nsColor: .windowBackgroundColor)), width: 320)
    } else if let name = value("--window"), let section = SidebarSection(rawValue: name) {
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        data = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: section,
                                       selectedId: value("--select"), projectId: value("--project"))
                                .defaultAppStorage(defaults)
                                .background(Color(nsColor: .windowBackgroundColor)),
                            width: value("--width").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil } ?? 1100,
                            height: 640,
                            chrome: true)
    } else {
        return snapshotUsage()
    }
    guard let data else { return 1 }
    do { try data.write(to: URL(fileURLWithPath: path)) } catch { return 1 }
    return 0
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot") {
    // A missing path (or the next flag where the path should be) prints usage instead of launching the app.
    guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { exit(snapshotUsage()) }
    NSApplication.shared.setActivationPolicy(.accessory)
    exit(MainActor.assumeIsolated { snapshot(to: args[i + 1], args: args) })
}

// No Dock icon at launch even when run outside the .app bundle (LSUIElement covers the bundle); the
// window adds one while it is open (DockPresence).
NSApplication.shared.setActivationPolicy(.accessory)
CCSessionMonitorApp.main()
