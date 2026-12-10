import Foundation
import Observation

/// Which projects of the Worktrees table are expanded. Kept by the window, like `TableOrders`, so it outlives the
/// table's views when the window closes or another section is shown.
@MainActor @Observable public final class WorktreeExpansion {
    /// The reader's own toggles, by repo path. A project not here is expanded when it has a blocked worktree.
    var toggled: [String: Bool] = [:]
    /// Toggles made while filter text is typed (every project starts expanded then); dropped when it is cleared.
    var whileFiltering: [String: Bool] = [:]
    public init() {}

    /// Filter text counts as `matches` reads it.
    static func isFiltering(_ filter: String) -> Bool { !filter.trimmingCharacters(in: .whitespaces).isEmpty }

    func isExpanded(_ g: WorktreeGroup, filtering: Bool) -> Bool {
        filtering ? whileFiltering[g.repo] ?? true : toggled[g.repo] ?? g.anyBlocked
    }

    func set(_ g: WorktreeGroup, expanded: Bool, filtering: Bool) {
        if filtering { whileFiltering[g.repo] = expanded } else { toggled[g.repo] = expanded }
    }

    func filterCleared() { whileFiltering = [:] }

    /// A worktree a route selects is shown: its project opens, filtered or not.
    func reveal(repo: String) {
        toggled[repo] = true
        whileFiltering[repo] = true
    }
}
