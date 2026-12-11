import AppKit
import SessionMonitorCore
import SwiftUI

public struct PopoverView: View {
    @ObservedObject var store: Store
    let prefsOverride: AttentionPrefs?
    /// `nil` in snapshots, tests and anything that is not the running app: no update row or menu items.
    let updates: UpdateChecker?
    @AppStorage("popover.flagged") private var flagged: AttentionMode = .hidden
    @AppStorage("popover.safe") private var safe: AttentionMode = .hidden
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    public init(store: Store, prefsOverride: AttentionPrefs? = nil, updates: UpdateChecker? = nil) {
        self.store = store
        self.prefsOverride = prefsOverride
        self.updates = updates
    }

    var prefs: AttentionPrefs { prefsOverride ?? AttentionPrefs(flagged: flagged, safe: safe) }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date.timeIntervalSince1970
            let status = StatusLine(store.report)
            let list = Attention.list(store.report, prefs: prefs, now: now)
            VStack(alignment: .leading, spacing: 8) {
                header(status)
                if !list.rows.isEmpty || list.hint != nil {
                    Divider()
                    rows(list)
                }
                if let updates { UpdateRow(updates: updates) }
                Divider()
                footer
            }
            .padding(14)
            .frame(width: 320, alignment: .leading)
        }
    }

    func header(_ s: StatusLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(level: s.level)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title).font(.headline)
                if let sub = s.subtitle { Text(sub).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder func rows(_ list: AttentionList) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(list.rows.enumerated()), id: \.element.id) { i, item in
                if item.isOptional, i == 0 || !list.rows[i - 1].isOptional {
                    Text("For later").font(.caption).foregroundStyle(.tertiary).padding(.top, 4)
                }
                row(item)
            }
            if let hint = list.hint {
                Button { go(hint.route) } label: {
                    HStack {
                        Text(hint.text).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
    }

    func row(_ item: AttentionItem) -> some View {
        Button { go(item.route) } label: {
            HStack(spacing: 8) {
                Image(systemName: icon(item.kind)).foregroundStyle(tint(item.kind)).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).lineLimit(1)
                        .font(item.monospaced ? .system(.body, design: .monospaced) : .body)
                    if let sub = item.subtitle {
                        Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let t = item.trailing { Text(t).monospacedDigit().foregroundStyle(.secondary) }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    func icon(_ k: AttentionItem.Kind) -> String {
        switch k {
        case .waiting: "hand.raised"
        case .stuck: "exclamationmark.octagon"
        case .flagged: "heart.text.square"
        case .safe: "folder"
        case .more: "ellipsis.circle"
        }
    }

    func tint(_ k: AttentionItem.Kind) -> Color {
        switch k {
        case .waiting, .flagged: .orange
        case .stuck: .red
        case .safe, .more: .secondary
        }
    }

    var footer: some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(store.lastFastScan.map { "updated \(Fmt.duration(ctx.date.timeIntervalSince($0))) ago" } ?? "")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button { store.refreshFull() } label: {
                if store.fullScanning { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless).help("Full rescan").disabled(store.fullScanning)
            Spacer()
            Button("Open window") { go(nil) }.keyboardShortcut("o")
            Menu {
                Picker("Flagged live sessions", selection: $flagged) {
                    ForEach(AttentionMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Safe-to-remove worktrees", selection: $safe) {
                    ForEach(AttentionMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Divider()
                if let updates {
                    UpdateMenuItems(updates: updates)
                    Divider()
                }
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: { Image(systemName: "gearshape") }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    /// Closes the popover and brings the window up, at `route` when given.
    func go(_ route: Route?) {
        if let route { store.open(route) }
        dismiss()
        openWindow(id: "main")
        NSApp.activate()
    }
}
