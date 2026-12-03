import Foundation

public enum Selection {
    /// The selection survives only while its row is among the rows currently shown.
    public static func kept(_ id: String?, shownIds: [String]) -> String? {
        guard let id, shownIds.contains(id) else { return nil }
        return id
    }
}

extension Chip {
    /// The selected chip if it still exists, else "all".
    public static func active(_ id: String, in chips: [Chip]) -> String {
        chips.contains { $0.id == id } ? id : "all"
    }
}

/// A transient message under a detail action, tied to one row, section and action.
struct ActionNote: Equatable {
    let section: SidebarSection
    let rowId: String
    let actionId: String
    let text: String
    let token = UUID()

    func matches(section: SidebarSection, rowId: String?, actionId: String) -> Bool {
        self.section == section && self.rowId == rowId && self.actionId == actionId
    }
}
