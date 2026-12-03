import AppKit
import SessionMonitorCore
import SwiftUI

public struct MenuBarLabel: View {
    @ObservedObject var store: Store
    public init(store: Store) { self.store = store }

    public var body: some View {
        let b = Badge(store.report)
        HStack(spacing: 2) {
            Image(systemName: b.symbol)
            if !b.title.isEmpty { Text(b.title).monospacedDigit() }
        }
        .onAppear { store.start() }
    }
}

public struct MenuPanel: View {
    @ObservedObject var store: Store
    /// false renders the sections inline (ImageRenderer cannot draw ScrollView content).
    let scrolls: Bool
    public init(store: Store, scrolls: Bool = true) { self.store = store; self.scrolls = scrolls }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let r = store.report {
                metrics(r)
                Divider()
                if scrolls {
                    // A fixed height: with only maxHeight the ScrollView collapses to zero
                    // inside a MenuBarExtra window (it sizes to the ideal height).
                    ScrollView { sections(r) }.frame(height: 560)
                } else {
                    sections(r)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Scanning transcripts…").foregroundStyle(.secondary) }
                    .padding(.vertical, 20)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 480)
    }

    func sections(_ r: Report) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            needsYou(r)
            tasks(r)
            health(r)
            leftovers(r)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var header: some View {
        HStack {
            Text("Claude sessions").font(.headline)
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(updatedText(ctx.date)).font(.caption).foregroundStyle(.secondary)
            }
            Button { store.refreshFull() } label: {
                if store.fullScanning { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless)
            .help("Full rescan, including leftovers")
            .disabled(store.fullScanning)
        }
    }

    func updatedText(_ now: Date) -> String {
        guard let f = store.lastFastScan else { return store.fullScanning ? "scanning…" : "" }
        return "updated \(Fmt.duration(now.timeIntervalSince(f))) ago"
    }

    func metrics(_ r: Report) -> some View {
        let stuck = r.backgroundTasks.filter { $0.state == .stuck }.count
        let waiting = r.needsYou.filter { $0.status == "waiting" }.count
        return HStack(spacing: 8) {
            Tile(label: "Live", value: "\(r.live.count)")
            Tile(label: "Waiting on you", value: "\(waiting)", tint: waiting > 0 ? .orange : nil)
            Tile(label: "Background tasks", value: "\(r.backgroundTasks.count)",
                 note: stuck > 0 ? "\(stuck) stuck" : nil, tint: stuck > 0 ? .red : nil)
            Tile(label: "Leftovers", value: r.leftovers.map { Fmt.bytes($0.worktreeBytes + $0.goneFolderBytes) } ?? "…")
        }
    }

    @ViewBuilder func needsYou(_ r: Report) -> some View {
        Section(title: "Needs you", systemImage: "hand.raised") {
            if r.needsYou.isEmpty { Empty("No session is waiting") }
            ForEach(Array(r.needsYou.prefix(8).enumerated()), id: \.offset) { _, n in
                HStack(spacing: 8) {
                    Pill(n.status == "waiting" ? n.reason : "idle", tint: n.status == "waiting" ? .orange : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(n.name ?? n.sessionId).lineLimit(1)
                        Text(Fmt.path(n.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(Fmt.duration(n.waitSeconds)).monospacedDigit().foregroundStyle(.secondary)
                }
                .help(n.cwd ?? "")
            }
            if r.needsYou.count > 8 { More(r.needsYou.count - 8, "sessions") }
        }
    }

    @ViewBuilder func tasks(_ r: Report) -> some View {
        Section(title: "Background tasks", systemImage: "terminal") {
            if r.backgroundTasks.isEmpty { Empty("No open background tasks in live sessions") }
            ForEach(r.backgroundTasks.prefix(10), id: \.id) { t in
                HStack(spacing: 8) {
                    Pill(t.state.rawValue, tint: t.state == .stuck ? .red : t.state == .running ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.label.isEmpty ? t.tool : t.label).font(.system(.body, design: .monospaced)).lineLimit(1)
                        Text("\(t.sessionName ?? Fmt.path(t.cwd)) · " +
                             (t.outputIdleSeconds.map { "output idle \(Fmt.duration($0))" } ?? "no output file"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(Fmt.duration(t.ageSeconds)).monospacedDigit().foregroundStyle(.secondary)
                }
                .help(t.label)
            }
            if r.backgroundTasks.count > 10 { More(r.backgroundTasks.count - 10, "tasks") }
            if r.stats.openTasksInEndedSessions > 0 {
                Text("\(r.stats.openTasksInEndedSessions) never closed in sessions that ended")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func health(_ r: Report) -> some View {
        Section(title: "Session health", systemImage: "heart.text.square") {
            if r.health.isEmpty { Empty("No flags") }
            ForEach(r.health.prefix(8), id: \.sessionId) { h in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if h.live { Pill("live", tint: .blue) }
                        Text(Fmt.path(h.cwd)).lineLimit(1)
                        Spacer()
                        Text(Fmt.duration(h.lastActivity.map { Date().timeIntervalSince1970 - $0 }) + " ago")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(h.flags.map(\.detail).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .help(h.cwd ?? "")
            }
            if r.health.count > 8 {
                Text("\(r.health.count - 8) more flagged sessions (ccsm --json)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func leftovers(_ r: Report) -> some View {
        Section(title: "Leftovers", systemImage: "folder") {
            if let l = r.leftovers {
                let safe = l.worktrees.filter(\.safeToRemove)
                let gone = l.transcriptFolders.filter { $0.cwdState == .gone }
                Text("\(l.worktrees.count) worktrees, \(Fmt.bytes(l.worktreeBytes)) · safe to remove \(safe.count) (\(Fmt.bytes(l.safeWorktreeBytes)))")
                    .font(.callout)
                Text("\(gone.count) transcript folders for deleted directories, \(Fmt.bytes(l.goneFolderBytes))")
                    .font(.callout)
                ForEach(safe.prefix(5), id: \.path) { w in
                    HStack(spacing: 8) {
                        Pill("safe", tint: .green)
                        Text(Fmt.path(w.path)).lineLimit(1)
                        Spacer()
                        Text("\(Fmt.bytes(w.sizeBytes)) · \(w.ageDays)d").font(.caption).foregroundStyle(.secondary)
                        Button { reveal(w.path) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.borderless).help("Show in Finder")
                    }
                }
                Text("Read-only: nothing is removed from here.").font(.caption).foregroundStyle(.tertiary)
            } else {
                Empty(store.fullScanning ? "Scanning worktrees…" : "Not scanned yet")
            }
        }
    }

    var footer: some View {
        HStack {
            if let r = store.report {
                Text("\(r.stats.transcriptsScanned) transcripts · \(r.stats.durationMs) ms")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

struct Section<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            content
        }
    }
}

struct Tile: View {
    let label: String
    let value: String
    var note: String? = nil
    var tint: Color? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.title3.weight(.medium)).foregroundStyle(tint ?? .primary)
                if let note { Text(note).font(.caption).foregroundStyle(tint ?? .secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct Pill: View {
    let text: String
    let tint: Color
    init(_ text: String, tint: Color) { self.text = text; self.tint = tint }
    var body: some View {
        Text(text).font(.caption2.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            .frame(minWidth: 64, alignment: .leading)
    }
}

struct More: View {
    let text: String
    init(_ n: Int, _ what: String) { text = "\(n) more \(what) (ccsm --json)" }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

struct Empty: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.tertiary) }
}
