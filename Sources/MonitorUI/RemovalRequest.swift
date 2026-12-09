import Foundation
import SessionMonitorCore

/// One row of the removal sheet: an item as the user counts it, shown as on the Projects page.
public struct RemovalRow: Identifiable, Equatable, Sendable {
    /// The page row's id.
    public var id: String
    public var item: RemovalItem
    public var title: String
    public var systemImage: String
    public var tone: Tone
    public var iconHelp: String
    /// What removing this row frees, each file counted once; nil for a worktree never measured.
    public var bytes: Int64?
    /// A gone folder: the sessions in it, and the ticked transcript rows that go with it.
    public var sessions = 0
    public var coveredTranscripts = 0
}

/// What the user asked to remove. Copied from the page when the sheet opens, so it stays right after the rows go.
public struct RemovalRequest: Identifiable {
    public let id = UUID()
    /// Everything to remove, in page order. A transcript covered by a ticked folder is here too (it goes with
    /// the folder) but has no row of its own.
    public var items: [(row: String, item: RemovalItem)]
    public var rows: [RemovalRow]
    public var defaultName: String?
    /// `RemovalSelection.bytes`: each file once.
    public var bytes: Int64
    /// Some worktree's size was never measured: `bytes` is a lower bound.
    public var sizeUnknown: Bool
    /// Items as the user counts them (`RemovalSelection.count`).
    public var count: Int { rows.count }

    public static func build(_ sel: Set<String>, _ rem: [String: Removable], rows pageRows: [ProjectItemRow],
                             defaultName: String?) -> RemovalRequest {
        let page = pageRows.flatMap { [$0] + $0.children }
        let byId = Dictionary(page.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let onPage = page.map(\.id).filter { sel.contains($0) && rem[$0] != nil }
        let seen = Set(onPage)
        // Page order; a ticked row the page did not pass in goes last.
        let ids = onPage + sel.filter { rem[$0] != nil && !seen.contains($0) }.sorted()
        // Files of ticked gone folders: path → bytes (as RemovalSelection.bytes/count).
        let covered = ids.compactMap { rem[$0] }.reduce(into: [String: Int64]()) { $0.merge($1.covered) { a, _ in a } }
        var rows: [RemovalRow] = []
        var folded: [String: Int] = [:]
        for id in ids {
            let r = rem[id]!
            var bytes: Int64? = r.sizeKnown ? r.bytes : nil
            if case .transcript = r.item {
                if !r.paths.isEmpty, r.paths.allSatisfy({ covered[$0] != nil }) {
                    // Goes with its folder: counted there, no row.
                    if let f = ids.first(where: { rem[$0]!.covered[r.paths[0]] != nil }) { folded[f, default: 0] += 1 }
                    continue
                }
                bytes = max(0, r.bytes - r.paths.reduce(Int64(0)) { $0 + (covered[$1] ?? 0) })
            }
            let p = byId[id]
            var sessions = 0
            if case .goneFolder = r.item { sessions = r.covered.count }
            rows.append(RemovalRow(id: id, item: r.item, title: p?.title ?? RemovalText.name(r.item),
                                   systemImage: p?.systemImage ?? "doc", tone: p?.tone ?? .idle, iconHelp: p?.iconHelp ?? "",
                                   bytes: bytes, sessions: sessions))
        }
        for i in rows.indices { rows[i].coveredTranscripts = folded[rows[i].id] ?? 0 }
        return RemovalRequest(items: ids.map { (row: $0, item: rem[$0]!.item) }, rows: rows, defaultName: defaultName,
                              bytes: RemovalSelection.bytes(sel, rem), sizeUnknown: rows.contains { $0.bytes == nil })
    }
}
