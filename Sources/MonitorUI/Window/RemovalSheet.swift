import AppKit
import SessionMonitorCore
import SwiftUI

/// The confirmation for what the user ticked on the Projects page, laid out like an `NSAlert`: a summary up front,
/// one row per item with its steps behind a disclosure. Its destructive button is the only control in the app that
/// removes anything.
public struct RemovalSheet: View {
    public enum Phase: Equatable { case preview, running, done([RemovalResult]) }

    /// The item list's height cap; past it the list scrolls.
    static let listCap: CGFloat = 320

    @ObservedObject var store: Store
    let request: RemovalRequest
    let onClose: ([RemovalResult]?) -> Void
    @State private var ignored: [String: IgnoredSummary]
    @State private var phase: Phase
    @State private var expanded: Set<String> = []
    private let loadIgnored: Bool

    /// `ignored` and `phase` are for snapshots; the app passes neither.
    public init(store: Store, request: RemovalRequest, ignored: [String: IgnoredSummary]? = nil, phase: Phase = .preview,
                onClose: @escaping ([RemovalResult]?) -> Void) {
        self.store = store
        self.request = request
        self.onClose = onClose
        _ignored = State(initialValue: ignored ?? [:])
        _phase = State(initialValue: phase)
        loadIgnored = ignored == nil
    }

    var worktreePaths: [String] {
        request.items.compactMap { e in
            if case .worktree(let p, _) = e.item { return p }
            return nil
        }
    }

    /// Every worktree's ignored files are listed, and none failed.
    static func ready(worktrees: [String], ignored: [String: IgnoredSummary]) -> Bool {
        worktrees.allSatisfy { ignored[$0].map { !$0.failed } ?? false }
    }

    var ignoredReady: Bool { Self.ready(worktrees: worktreePaths, ignored: ignored) }
    var listing: Bool { worktreePaths.contains { ignored[$0] == nil } }
    var hasBranch: Bool { request.items.contains { RemovalText.isBranch($0.item) } }

    func ignoredFor(_ item: RemovalItem) -> IgnoredSummary? {
        if case .worktree(let p, _) = item { return ignored[p] }
        return nil
    }

    /// The finished view's list: what was skipped or only partly done, each with why. A result with no row of
    /// its own (a transcript folded into its folder) belongs to that folder and is not listed, unless something
    /// of it moved on its own: then it is listed by name.
    static func notDone(_ results: [RemovalResult], rows: [RemovalRow]) -> [(row: RemovalRow, reason: String)] {
        results.compactMap { res in
            guard let why = RemovalText.reason(res) else { return nil }
            if let row = rows.first(where: { $0.item == res.item }) { return (row, why) }
            guard !res.trashed.isEmpty else { return nil }
            return (RemovalRow(id: RemovalText.name(res.item), item: res.item, title: RemovalText.name(res.item),
                               systemImage: "doc", tone: .idle, iconHelp: "", bytes: nil), why)
        }
    }

    /// Transcripts sent to the remover with their folder, without a row of their own.
    var folded: Set<RemovalItem> { Set(request.items.map(\.item)).subtracting(request.rows.map(\.item)) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                alertIcon
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    subtitle
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            content
            buttons
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(phase != .preview)
        .task {
            if loadIgnored, !worktreePaths.isEmpty { ignored = await store.ignoredSummaries(worktreePaths) }
        }
    }

    var alertIcon: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage ?? NSImage())
            .resizable()
            .frame(width: 64, height: 64)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 24))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, .yellow)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Warning")
    }

    var title: String {
        switch phase {
        case .preview: RemovalText.message(request.items.map(\.item), count: request.count)
        case .running: hasBranch ? "Removing…" : "Moving to the Trash…"
        case .done(let r): RemovalText.finishedMessage(r, count: request.count, folded: folded)
        }
    }

    @ViewBuilder var subtitle: some View {
        switch phase {
        case .preview:
            Text(RemovalText.informative(request.items.map(\.item), bytes: request.bytes, sizeUnknown: request.sizeUnknown,
                                         defaultName: request.defaultName))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .running:
            let p = store.removalProgress
            let total = max(p?.total ?? 1, 1)
            ProgressView(value: Double(p?.done ?? 0), total: Double(total))
            Text(store.fullScanning ? "Waiting for the scan to finish" : "Step \(min((p?.done ?? 0) + 1, total)) of \(total)")
                .font(.callout).foregroundStyle(.secondary)
        case .done(let r):
            if !RemovalText.allRemoved(r, folded: folded) {
                Text(RemovalText.finishedDetail(r, folded: folded)).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder var content: some View {
        switch phase {
        case .preview:
            box { rowList(request.rows) { previewRow($0) } }
        case .running:
            box { rowList(request.rows) { rowLabel($0, secondary: secondary($0)) } }
                .disabled(true).opacity(0.6).accessibilityHidden(true)
        case .done(let r):
            let left = Self.notDone(r, rows: request.rows)
            if !left.isEmpty {
                box {
                    ForEach(Array(left.enumerated()), id: \.offset) { i, e in
                        if i > 0 { Divider() }
                        rowLabel(e.row, secondary: e.reason).padding(.horizontal, 10).padding(.vertical, 6)
                    }
                }
            }
            movedList(r)
        }
    }

    /// A bordered box as tall as its content, at most `listCap`; past that it scrolls.
    func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let stack = VStack(alignment: .leading, spacing: 0) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        return ScrollView { stack }
            .frame(maxHeight: Self.listCap)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
    }

    func rowList<Row: View>(_ rows: [RemovalRow], @ViewBuilder _ row: @escaping (RemovalRow) -> Row) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
            if i > 0 { Divider() }
            row(r).padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    func secondary(_ row: RemovalRow) -> String {
        RemovalText.secondaryLine(row.item, bytes: row.bytes, defaultName: request.defaultName, sessions: row.sessions,
                                  coveredTranscripts: row.coveredTranscripts)
    }

    func rowLabel(_ row: RemovalRow, secondary: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: row.systemImage).foregroundStyle(row.tone.color).frame(width: 16)
                .accessibilityLabel(row.iconHelp.isEmpty ? RemovalText.kindLabel(row.item) : row.iconHelp)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).lineLimit(1).truncationMode(.middle).help(row.title)
                Text(secondary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func previewRow(_ row: RemovalRow) -> some View {
        let entry = RemovalText.entry(id: row.id, row.item, defaultName: request.defaultName, ignored: ignoredFor(row.item))
        let open = Binding(get: { expanded.contains(row.id) },
                           set: { if $0 { expanded.insert(row.id) } else { expanded.remove(row.id) } })
        return DisclosureGroup(isExpanded: open) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(entry.steps, id: \.self) { Text(RemovalText.styled($0)) }
                Text(RemovalText.styled("Loses: " + entry.loses))
            }
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 22)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                rowLabel(row, secondary: secondary(row))
                // Ignored files stay on screen with the row collapsed (HANDOFF: removal must show them).
                if case .worktree = row.item { ignoredLines(row.item) }
            }
        }
    }

    @ViewBuilder func ignoredLines(_ item: RemovalItem) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let s = ignoredFor(item) {
                ForEach(RemovalText.ignoredLines(s), id: \.self) { Text($0).foregroundStyle(s.failed ? Color.red : Color.secondary) }
            } else {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini).accessibilityLabel("Listing ignored files")
                    Text("Listing ignored files…").foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption)
        .padding(.leading, 22)
    }

    @ViewBuilder func movedList(_ r: [RemovalResult]) -> some View {
        let moved = r.flatMap(\.trashed)
        if !moved.isEmpty {
            DisclosureGroup("Moved to the Trash (\(Fmt.plural(moved.count, "path")))") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Use Finder's Put Back, or move them back to these paths.").font(.caption).foregroundStyle(.secondary)
                    box {
                        ForEach(moved, id: \.original) {
                            Text($0.original).font(.caption.monospaced()).textSelection(.enabled)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder var buttons: some View {
        switch phase {
        case .preview:
            if let failed = RemovalText.listingFailed(worktreePaths.filter { ignored[$0]?.failed == true }
                                                                   .map { ($0 as NSString).lastPathComponent }) {
                Text(failed).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if listing { ProgressView().controlSize(.small).accessibilityLabel("Listing ignored files") }
                Button("Cancel", role: .cancel) { onClose(nil) }.keyboardShortcut(.cancelAction)
                // No default-action shortcut: Return must not remove anything. Disabled until every worktree's
                // ignored files are on screen (HANDOFF), and for good when one listing failed.
                Button(hasBranch ? "Remove" : "Move to Trash", role: .destructive) { start() }
                    .disabled(!ignoredReady)
            }
        case .running:
            HStack {
                Spacer()
                Button("Cancel") {}.disabled(true)
                Button(hasBranch ? "Remove" : "Move to Trash") {}.disabled(true)
            }
        case .done(let r):
            HStack {
                Spacer()
                // Escape closes the finished view too; closing it removes nothing. One button can carry one
                // shortcut, so an invisible twin carries Escape.
                Button("") { onClose(r) }.keyboardShortcut(.cancelAction)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                Button("OK") { onClose(r) }.keyboardShortcut(.defaultAction)
            }
        }
    }

    func start() {
        let items = request.items.map(\.item)
        phase = .running
        Task {
            let r = await store.remove(items)
            phase = .done(r)
        }
    }
}
