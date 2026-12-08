import Foundation
import SessionMonitorCore

public struct SidebarBadge: Equatable, Sendable {
    public var count: Int
    /// Coloured: only background tasks with at least one stuck task.
    public var alert: Bool
    /// The count is not known (live sessions could not be read).
    public var unknown: Bool = false
    /// With `unknown`: some sessions were read, so `count` is a lower bound even when 0.
    public var partlyKnown: Bool = false
    /// Badge text; nil hides it. "?" when nothing is known, "5?" when 5 are known and there may be more.
    public var label: String? {
        guard unknown else { return count == 0 ? nil : "\(count)" }
        return count > 0 || partlyKnown ? "\(count)?" : "?"
    }
}

public enum Summaries {
    /// Toolbar summary over all rows (filter and chips ignored). nil while there is no data.
    public static func text(_ s: SidebarSection, _ r: Report?) -> String? {
        guard let r else { return nil }
        // Live sessions and their tasks come from the sessions folder: with it unreadable nothing is
        // known, with one file unreadable the counts are a lower bound.
        let unknown = r.stats.sessionsDirError != nil
        if unknown && r.live.isEmpty && (s == .sessions || s == .tasks) { return "Can't read live sessions" }
        let incomplete = unknown ? " · incomplete" : ""
        switch s {
        case .projects: return nil
        case .sessions:
            let waiting = r.needsYou.filter { $0.status == "waiting" }.count
            return "\(r.live.count) live · \(waiting) waiting" + incomplete
        case .tasks:
            let stuck = r.backgroundTasks.filter { $0.state == .stuck }.count
            return "\(r.backgroundTasks.count) open · \(stuck) stuck" + incomplete
        case .health:
            return "\(r.health.count) flagged · \(r.health.filter(\.live).count) live"
        case .worktrees:
            guard let l = r.leftovers else { return nil }
            let safe = l.worktrees.filter(\.safeToRemove).count
            return "\(l.worktrees.count) · \(Fmt.bytes(l.worktreeBytes)) · \(safe) safe (\(Fmt.bytes(l.safeWorktreeBytes)))"
        case .folders:
            guard let l = r.leftovers else { return nil }
            let gone = l.transcriptFolders.filter { $0.cwdState == .gone }.count
            let undetermined = l.transcriptFolders.filter { $0.cwdState == .undetermined }.count
            return "\(gone) gone · \(Fmt.bytes(l.goneFolderBytes))" + (undetermined > 0 ? " · \(undetermined) undetermined" : "")
        }
    }

    /// Sidebar badge; the view hides it when its `label` is nil (count 0 with everything known).
    public static func badge(_ s: SidebarSection, _ r: Report?) -> SidebarBadge {
        guard let r else { return SidebarBadge(count: 0, alert: false) }
        let unknown = r.stats.sessionsDirError != nil
        switch s {
        case .projects: return SidebarBadge(count: 0, alert: false)
        case .sessions:
            return SidebarBadge(count: r.live.count, alert: unknown, unknown: unknown)
        case .tasks: return SidebarBadge(count: r.backgroundTasks.count,
                                         alert: unknown || r.backgroundTasks.contains { $0.state == .stuck },
                                         unknown: unknown, partlyKnown: unknown && !r.live.isEmpty)
        case .health: return SidebarBadge(count: r.health.count, alert: false)
        case .worktrees: return SidebarBadge(count: r.leftovers?.worktrees.count ?? 0, alert: false)
        case .folders: return SidebarBadge(count: r.leftovers?.transcriptFolders.filter { $0.cwdState == .gone }.count ?? 0,
                                           alert: false)
        }
    }

    /// Like `emptyText(_:)`, but an empty Sessions or Tasks list says when live sessions could not be read.
    public static func emptyText(_ s: SidebarSection, _ r: Report?) -> String {
        if s == .sessions || s == .tasks, let r, let e = r.stats.sessionsDirError {
            if r.live.isEmpty { return "Can't read live sessions: \(e)" }
            if s == .tasks { return "No open background tasks in the sessions that could be read" }
        }
        return emptyText(s)
    }

    public static func emptyText(_ s: SidebarSection) -> String {
        switch s {
        case .projects: "No projects found"
        case .sessions: "No live sessions"
        case .tasks: "No open background tasks"
        case .health: "No flagged sessions"
        case .worktrees: "No worktrees"
        case .folders: "No transcript folders for deleted directories"
        }
    }
}
