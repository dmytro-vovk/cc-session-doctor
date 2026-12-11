import AppKit
import MonitorUI
import SessionMonitorCore
import SwiftUI

struct CCSessionDoctorApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store, updates: UpdateWiring.shared.checker)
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
    FileHandle.standardError.write(Data("usage: --snapshot out.png --popover attention|clear [--flagged row|hint|hidden] [--safe row|hint|hidden] | --window projects|sessions|tasks|health|worktrees|folders [--project <id>] [--select <row id>] [--width <points>] [--tick all-safe] | --sheet preview|results [--project <id>] (each also [--appearance light|dark])\n".utf8))
    return 2
}

/// `--snapshot out.png --popover attention|clear` renders the popover from a sample report.
/// `--snapshot out.png --window <section>` renders the window (Task 8).
@MainActor func snapshot(to path: String, args: [String]) -> Int32 {
    func value(_ flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }
    if let name = value("--appearance") {
        guard let appearance = SnapshotAppearance(rawValue: name) else { return snapshotUsage() }
        appearance.apply()
    }
    // Snapshots must not touch the real preferences (window.section): use a throwaway suite.
    let suite = "dev.dv.ccsessiondoctor.snapshot"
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
        // The sample folders do not exist: hand the sample project its README so the pane is not empty.
        store.showReadme(SampleProjects.readme, forProject: "repo:/Users/me/Projects/shop")
        data = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: section,
                                       selectedId: value("--select"), projectId: value("--project"),
                                       tick: value("--tick"))
                                .defaultAppStorage(defaults)
                                .background(Color(nsColor: .windowBackgroundColor)),
                            width: value("--width").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil } ?? 1100,
                            height: 640,
                            chrome: true)
    } else if let sheet = value("--sheet"), sheet == "preview" || sheet == "results" {
        let report = SampleReports.attention(now: now), inv = SampleProjects.inventory(now: now)
        store.show(report, inventory: inv)
        let pid = value("--project") ?? "repo:/Users/me/Projects/shop"
        let rem = RemovalSelection.removables(pid, inv, report: report)
        // Everything safe plus one transcript, so every kind of entry shows.
        let ids = RemovalSelection.allSafe(rem).union(rem.keys.filter { $0.contains("|session:") }.sorted().prefix(1)).sorted()
        let request = RemovalRequest.build(Set(ids), rem, rows: ProjectRows.page(pid, inv, report: report, now: now),
                                           defaultName: "main")
        let sample = IgnoredSummary(top: [.init(path: ".build/", bytes: 96 << 20), .init(path: "coverage/", bytes: 4 << 20)],
                                    restCount: 3, restBytes: 12 << 10, failed: false)
        var ignored: [String: IgnoredSummary] = [:]
        for e in request.items { if case .worktree(let p, _) = e.item { ignored[p] = sample } }
        let results = request.items.enumerated().map { n, e -> RemovalResult in
            if n == 0 { return RemovalResult(item: e.item, outcome: .skipped("moved since the preview")) }
            let path: String = switch e.item {
            case let .worktree(p, _), let .goneFolder(p), let .leftover(_, _, p): p
            case let .transcript(_, ps): ps.first ?? ""
            case let .branch(_, name, _, _): name
            }
            return RemovalResult(item: e.item, outcome: .removed, trashed: [TrashedPath(original: path, inTrash: nil)])
        }
        data = Snapshot.png(RemovalSheet(store: store, request: request, ignored: ignored,
                                         phase: sheet == "results" ? .done(results) : .preview, onClose: { _ in })
                                .background(Color(nsColor: .windowBackgroundColor)),
                            width: 520)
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
// Carry over what the app kept under its old name (CC Session Monitor): preferences, transcript cache.
if Bundle.main.bundleIdentifier != nil {
    LegacyName.migratePreferences(old: UserDefaults.standard.persistentDomain(forName: LegacyName.oldDefaultsDomain),
                                  into: .standard)
}
LegacyName.migrateCache()
// Only the real launch checks for updates (never --snapshot above, ccsd or tests).
MainActor.assumeIsolated { UpdateWiring.shared.start() }
CCSessionDoctorApp.main()
