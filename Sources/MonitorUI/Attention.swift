import Foundation
import SessionMonitorCore

/// The popover's first line. Counts only sessions waiting on you and stuck tasks (the same
/// two numbers as the menu bar badge); optional rows never change it.
public struct StatusLine: Equatable {
    public enum Level: Equatable { case loading, clear, waiting, stuck }
    public var level: Level
    public var title: String
    public var subtitle: String?

    public init(level: Level, title: String, subtitle: String?) {
        self.level = level; self.title = title; self.subtitle = subtitle
    }

    /// The raw sessions error (a file name and strerror) is cut to this many characters.
    static let maxErrorLength = 120

    static func clip(_ e: String) -> String {
        e.count <= maxErrorLength ? e : String(e.prefix(maxErrorLength - 1)) + "…"
    }

    public init(_ r: Report?) {
        guard let r else {
            self.init(level: .loading, title: "Scanning transcripts…", subtitle: nil)
            return
        }
        let waiting = r.needsYou.filter { $0.status == "waiting" }.count
        let stuck = r.backgroundTasks.filter { $0.state == .stuck }.count
        let live = r.live.count
        let lives = Fmt.plural(live, "live session")
        if let e = r.stats.sessionsDirError.map(Self.clip) { // an empty list would read as "All clear"
            guard live > 0 else {
                self.init(level: .stuck, title: "Can't read live sessions", subtitle: e)
                return
            }
            // Some session files were read: keep what they say, marked incomplete.
            let known = [waiting > 0 ? "\(waiting) waiting" : nil, stuck > 0 ? "\(stuck) stuck" : nil, lives, e]
            self.init(level: .stuck, title: "Can't read all live sessions",
                      subtitle: known.compactMap { $0 }.joined(separator: " · "))
            return
        }
        if waiting == 0 && stuck == 0 {
            self.init(level: .clear, title: "All clear",
                      subtitle: live == 0 ? "No live sessions" : "\(lives), nothing needs you")
            return
        }
        let parts = [waiting > 0 ? "\(waiting) waiting" : nil, stuck > 0 ? "\(stuck) stuck" : nil].compactMap { $0 }
        self.init(level: stuck > 0 ? .stuck : .waiting, title: parts.joined(separator: " · "), subtitle: lives)
    }
}

/// How an optional popover kind is shown.
public enum AttentionMode: String, CaseIterable, Sendable {
    case row, hint, hidden
    public var title: String {
        switch self {
        case .row: "Row"
        case .hint: "Hint line"
        case .hidden: "Hidden"
        }
    }
}

public struct AttentionPrefs: Equatable, Sendable {
    public var flagged: AttentionMode
    public var safe: AttentionMode
    public init(flagged: AttentionMode = .hidden, safe: AttentionMode = .hidden) {
        self.flagged = flagged; self.safe = safe
    }
}

public struct AttentionItem: Identifiable, Equatable {
    public enum Kind: Equatable { case waiting, stuck, flagged, safe, more }
    public var id: String
    public var kind: Kind
    public var title: String
    public var subtitle: String?
    public var trailing: String?
    public var monospaced = false
    public var route: Route
    /// Rows of the optional kinds sit under a "For later" label.
    public var isOptional: Bool { kind == .flagged || kind == .safe }
}

public struct AttentionHint: Equatable {
    public var text: String
    public var route: Route
}

public struct AttentionList: Equatable {
    public var rows: [AttentionItem]
    public var hint: AttentionHint?
}

public enum Attention {
    public static func list(_ r: Report?, prefs: AttentionPrefs, now: Double, limit: Int = 5) -> AttentionList {
        guard let r else { return AttentionList(rows: [], hint: nil) }
        let limit = max(1, limit)
        let dt = Fmt.elapsed(r, now: now)
        var items: [AttentionItem] = []

        for n in r.needsYou where n.status == "waiting" {
            // Same folder fallback as the Sessions table.
            let cwd = n.cwd.flatMap { $0.isEmpty ? nil : $0 } ?? r.health.first { $0.sessionId == n.sessionId }?.cwd
            items.append(AttentionItem(
                id: "w:\(n.pid)/\(n.sessionId)", kind: .waiting, title: n.name ?? n.sessionId,
                subtitle: [n.reason, Fmt.path(cwd)].joined(separator: " · "),
                trailing: Fmt.duration(n.waitSeconds.map { $0 + dt }),
                route: Route(.sessions, selectedId: "\(n.pid)")))
        }
        for t in r.backgroundTasks where t.state == .stuck {
            let idle = t.outputIdleSeconds.map { "output idle \(Fmt.duration($0 + dt))" } ?? "no output file"
            items.append(AttentionItem(
                id: "t:\(t.sessionId)/\(t.id)", kind: .stuck, title: t.label.isEmpty ? t.tool : t.label,
                subtitle: "\(idle) · \(t.sessionName ?? Fmt.path(t.cwd))",
                trailing: Fmt.duration(t.ageSeconds.map { $0 + dt }), monospaced: true,
                route: Route(.tasks, selectedId: "\(t.sessionId)/\(t.id)")))
        }

        let pidById = Dictionary(r.live.map { ($0.sessionId, $0.pid) }, uniquingKeysWith: { a, _ in a })
        let flagged = r.health.filter { h in h.live && h.flags.contains { $0.kind != "stuck_task" } }
        let flaggedItems = flagged.map { h -> AttentionItem in
            let route = pidById[h.sessionId].map { Route(.sessions, selectedId: "\($0)") }
                ?? Route(.health, selectedId: h.sessionId)
            return AttentionItem(
                id: "f:\(h.sessionId)", kind: .flagged, title: Fmt.path(h.cwd),
                subtitle: h.flags.filter { $0.kind != "stuck_task" }.prefix(2).map(\.detail).joined(separator: " · "),
                trailing: "live", route: route)
        }
        let safe = r.leftovers?.worktrees.filter(\.safeToRemove) ?? []
        let safeBytes = r.leftovers?.safeWorktreeBytes ?? 0
        let safeItem = safe.isEmpty ? nil : AttentionItem(
            id: "safe", kind: .safe, title: "\(Fmt.plural(safe.count, "worktree")) safe to remove",
            trailing: Fmt.bytes(safeBytes), route: Route(.worktrees, chip: "safe"))

        if prefs.flagged == .row { items += flaggedItems }
        if prefs.safe == .row, let safeItem { items.append(safeItem) }

        var hintParts: [(String, Route)] = []
        if prefs.flagged == .hint, !flagged.isEmpty {
            hintParts.append(("\(Fmt.plural(flagged.count, "live session")) flagged", Route(.sessions)))
        }
        if prefs.safe == .hint, safeItem != nil {
            hintParts.append(("\(Fmt.bytes(safeBytes)) safe to remove", Route(.worktrees, chip: "safe")))
        }
        let hint = hintParts.first.map { AttentionHint(text: hintParts.map(\.0).joined(separator: " · "), route: $0.1) }

        if items.count > limit {
            let shown = Array(items.prefix(limit - 1))
            let firstHidden = items[limit - 1]
            let more = AttentionItem(id: "more", kind: .more, title: "\(items.count - shown.count) more in the window",
                                     route: Route(firstHidden.route.section))
            items = shown + [more]
        }
        return AttentionList(rows: items, hint: hint)
    }
}
