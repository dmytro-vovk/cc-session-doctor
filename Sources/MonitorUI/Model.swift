import Foundation
import SessionMonitorCore

/// What the menu bar icon shows: only things that need action now.
/// Idle sessions are not counted (most sessions are idle most of the time).
public struct Badge: Equatable {
    public var waiting: Int
    public var stuck: Int
    public var loaded: Bool

    public init(_ r: Report?) {
        loaded = r != nil
        waiting = r?.needsYou.filter { $0.status == "waiting" }.count ?? 0
        stuck = r?.backgroundTasks.filter { $0.state == .stuck }.count ?? 0
    }

    public var count: Int { waiting + stuck }
    public var title: String { count > 0 ? "\(count)" : "" }
    public var symbol: String {
        if !loaded { return "hourglass" }
        return count > 0 ? "exclamationmark.bubble" : "bubble.left.and.bubble.right"
    }
}

public enum Merge {
    /// Combines the last full scan (history, leftovers) with a newer live-only scan.
    /// The fast scan is authoritative for anything about live sessions.
    public static func combine(full: Report?, fast: Report) -> Report {
        var r = fast
        guard let full else { return r }
        let liveIds = Set(fast.live.map(\.sessionId))
        let fastIds = Set(fast.health.map(\.sessionId))
        let past = full.health
            .filter { !liveIds.contains($0.sessionId) && !fastIds.contains($0.sessionId) }
            .map { h -> SessionHealth in var h = h; h.live = false; return h }
        r.health = (fast.health + past).sorted {
            ($0.live ? 1 : 0, $0.lastActivity ?? 0) > ($1.live ? 1 : 0, $1.lastActivity ?? 0)
        }
        r.leftovers = full.leftovers
        r.windowDays = full.windowDays
        return r
    }
}

public enum Fmt {
    public static func duration(_ s: Double?) -> String {
        guard let s else { return "?" }
        if s < 90 { return "\(Int(s))s" }
        if s < 5400 { return "\(Int(s / 60))m" }
        if s < 172_800 { return String(format: "%.1fh", s / 3600) }
        return "\(Int(s / 86400))d"
    }

    public static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    /// `repo › worktree` for Claude worktrees, else the path with `~` for home.
    public static func path(_ p: String?, home: String = NSHomeDirectory()) -> String {
        guard let p else { return "?" }
        let parts = p.components(separatedBy: "/.claude/worktrees/")
        if parts.count == 2 {
            let repo = (parts[0] as NSString).lastPathComponent
            let wt = parts[1].split(separator: "/").first.map(String.init) ?? parts[1]
            return "\(repo) › \(wt)"
        }
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }
}
