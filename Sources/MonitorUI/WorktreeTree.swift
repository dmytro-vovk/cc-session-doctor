import Foundation
import SessionMonitorCore

extension WorktreeRow {
    /// The project a worktree belongs to: its repo folder's name.
    public var projectName: String { (repo as NSString).lastPathComponent }
    /// The worktree alone: the part after `/.claude/worktrees/`, else the folder's name.
    public var name: String {
        let parts = id.components(separatedBy: "/.claude/worktrees/")
        if parts.count == 2, let first = parts[1].split(separator: "/").first { return String(first) }
        return (id as NSString).lastPathComponent
    }
}

/// One project's worktrees in the Worktrees table. Totals are over `children`, the worktrees shown under it.
public struct WorktreeGroup: Identifiable, Equatable {
    public static let idPrefix = "project:"
    public static func id(repo: String) -> String { idPrefix + repo }

    public var repo: String
    public var children: [WorktreeRow]
    /// Any of the project's worktrees is blocked, shown or not: such a project starts expanded.
    public var anyBlocked: Bool

    public var id: String { Self.id(repo: repo) }
    public var name: String { (repo as NSString).lastPathComponent }
    public var count: Int { children.count }
    public var safeCount: Int { children.filter(\.isSafe).count }
    public var blockedCount: Int { count - safeCount }
    public var allSafe: Bool { blockedCount == 0 }
    /// Total of the known sizes; nil when none is known.
    public var size: Int64? {
        let known = children.compactMap(\.size)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
    public var safeSize: Int64 { children.filter(\.isSafe).compactMap(\.size).reduce(0, +) }
    public var newestAgeDays: Int? { children.map(\.ageDays).min() }
    public var statusText: String { "\(safeCount) of \(count) safe" }
    public var sizeText: String { size.map(Fmt.bytes) ?? "?" }
    public var modifiedText: String { newestAgeDays.map { "\($0)d" } ?? "–" }

    public var facts: [Fact] {
        MonitorUI.facts([
            ("Repo", repo),
            ("Worktrees", "\(count)"),
            ("Safe", "\(safeCount) · \(Fmt.bytes(safeSize))"),
            ("Total size", sizeText),
            ("Newest modified", newestAgeDays.map { "\(Fmt.plural($0, "day")) ago" }),
        ])
    }
}

/// A row of the Worktrees table: a project or one of its worktrees.
public enum WorktreeNode: Identifiable, Equatable, SortableRow {
    case project(WorktreeGroup)
    case worktree(WorktreeRow)

    public typealias Column = WorktreeRow.Column
    public static let defaultOrder = [ColumnComparator<WorktreeNode>(.size, order: .reverse)]

    public var id: String {
        switch self {
        case let .project(g): g.id
        case let .worktree(w): w.id
        }
    }

    /// A project sorts by an aggregate of the column: name, blocked count, total size, newest.
    public func sortValue(_ c: Column) -> SortValue? {
        switch self {
        case let .worktree(w):
            return c == .worktree ? .text(w.name.lowercased()) : w.sortValue(c) // the name the row shows
        case let .project(g):
            switch c {
            case .worktree: return .text(g.name.lowercased())
            case .status: return .number(Double(g.blockedCount))
            case .size: return g.size.map { .number(Double($0)) }
            case .modified: return g.newestAgeDays.map { .number(Double($0)) }
            }
        }
    }
}

public enum WorktreeTree {
    /// `shown` (already filtered and chipped) grouped by repo; projects and their worktrees sorted by `order`.
    /// `all` decides which projects have a blocked worktree.
    public static func groups(_ shown: [WorktreeRow], all: [WorktreeRow],
                              order: [ColumnComparator<WorktreeNode>]) -> [WorktreeGroup] {
        let blocked = Set(all.filter { !$0.isSafe }.map(\.repo))
        let groups = Dictionary(grouping: shown, by: \.repo).map { repo, rows in
            WorktreeGroup(repo: repo,
                          children: sorted(rows.map(WorktreeNode.worktree), order).compactMap {
                              if case let .worktree(w) = $0 { w } else { nil }
                          },
                          anyBlocked: blocked.contains(repo))
        }
        return sorted(groups.map(WorktreeNode.project), order).compactMap {
            if case let .project(g) = $0 { g } else { nil }
        }
    }

    /// Ids of the rows on screen: every project, and the worktrees of expanded ones.
    public static func visibleIds(_ groups: [WorktreeGroup], expanded: (WorktreeGroup) -> Bool) -> [String] {
        groups.flatMap { g in [g.id] + (expanded(g) ? g.children.map(\.id) : []) }
    }

    /// The project row with this id, over all of its worktrees; nil for a worktree id or a project now gone.
    public static func group(_ id: String, in all: [WorktreeRow]) -> WorktreeGroup? {
        guard id.hasPrefix(WorktreeGroup.idPrefix) else { return nil }
        let repo = String(id.dropFirst(WorktreeGroup.idPrefix.count))
        let rows = all.filter { $0.repo == repo }
        return rows.isEmpty ? nil : WorktreeGroup(repo: repo, children: rows, anyBlocked: rows.contains { !$0.isSafe })
    }

    /// By `order`, then name, then id, so equal rows keep one order across refreshes.
    static func sorted(_ nodes: [WorktreeNode], _ order: [ColumnComparator<WorktreeNode>]) -> [WorktreeNode] {
        let comparators = order + [ColumnComparator(.worktree)]
        return nodes.sorted { a, b in
            for c in comparators {
                let r = c.compare(a, b)
                if r != .orderedSame { return r == .orderedAscending }
            }
            return a.id < b.id
        }
    }
}
