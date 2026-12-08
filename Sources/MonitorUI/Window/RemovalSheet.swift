import SessionMonitorCore
import SwiftUI

/// What the user asked to remove, row by row in page order.
public struct RemovalRequest: Identifiable {
    public let id = UUID()
    public var items: [(row: String, item: RemovalItem)]
    public var defaultName: String?
    /// Items as the user counts them (a folder's transcripts are part of it): `RemovalSelection.count`.
    public var count: Int
    public init(items: [(row: String, item: RemovalItem)], defaultName: String?, count: Int? = nil) {
        self.items = items; self.defaultName = defaultName; self.count = count ?? items.count
    }
}

/// The preview: every step per item, what is lost, where it goes. Its "Move to Trash" button is the only
/// control in the app that removes anything.
public struct RemovalSheet: View {
    public enum Phase: Equatable { case preview, running, done([RemovalResult]) }

    @ObservedObject var store: Store
    let request: RemovalRequest
    let onClose: ([RemovalResult]?) -> Void
    @State private var ignored: [String: IgnoredSummary]
    @State private var phase: Phase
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

    func ignoredFor(_ item: RemovalItem) -> IgnoredSummary? {
        if case .worktree(let p, _) = item { return ignored[p] }
        return nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch phase {
            case .preview: preview
            case .running: running
            case .done(let results): done(results)
            }
        }
        .padding(16)
        .frame(width: 560, height: 480)
        .interactiveDismissDisabled(phase != .preview)
        .task {
            if loadIgnored, !worktreePaths.isEmpty { ignored = await store.ignoredSummaries(worktreePaths) }
        }
    }

    @ViewBuilder var preview: some View {
        Text("Move \(Fmt.plural(request.count, "item")) to the Trash?").font(.headline)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(request.items, id: \.row) { e in
                    let entry = RemovalText.entry(id: e.row, e.item, defaultName: request.defaultName, ignored: ignoredFor(e.item))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title).font(.body.weight(.semibold))
                        ForEach(entry.steps, id: \.self) { Text("• " + $0).font(.callout) }
                        Text("Loses: " + entry.loses).font(.callout).foregroundStyle(.orange)
                        if case .worktree = e.item {
                            let lines = entry.ignored.map(RemovalText.ignoredLines) ?? ["Listing ignored files…"]
                            ForEach(lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).padding(.leading, 12) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Text(RemovalText.footer).font(.caption).foregroundStyle(.secondary)
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { onClose(nil) }.keyboardShortcut(.cancelAction)
            // No default-action shortcut: Return must not remove anything. Disabled until every worktree's
            // ignored files are on screen (HANDOFF), and for good when one listing failed.
            Button("Move \(Fmt.plural(request.count, "item")) to Trash", role: .destructive) { start() }
                .disabled(!ignoredReady)
        }
        if let failed = worktreePaths.first(where: { ignored[$0]?.failed == true }) {
            Text("The ignored files of \((failed as NSString).lastPathComponent) could not be listed: untick it to remove the rest.")
                .font(.caption).foregroundStyle(.red)
        }
    }

    @ViewBuilder var running: some View {
        Text("Moving to the Trash…").font(.headline)
        let p = store.removalProgress
        ProgressView(value: Double(p?.done ?? 0), total: Double(max(p?.total ?? 1, 1)))
        Text(store.fullScanning ? "Waiting for the scan to finish" : "Item \(min((p?.done ?? 0) + 1, max(request.count, 1))) of \(max(request.count, 1))")
            .foregroundStyle(.secondary)
        Spacer()
    }

    @ViewBuilder func done(_ results: [RemovalResult]) -> some View {
        Text("Done").font(.headline)
        Text(RemovalText.summary(results)).textSelection(.enabled)
        let moved = results.flatMap(\.trashed)
        if moved.isEmpty {
            Spacer()
        } else {
            Text("Moved to the Trash (use Finder's Put Back, or move them back to these paths):")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(moved, id: \.original) { Text($0.original).font(.caption.monospaced()).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        HStack {
            Spacer()
            Button("Done") { onClose(results) }.keyboardShortcut(.defaultAction)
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
