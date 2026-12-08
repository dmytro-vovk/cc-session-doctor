import Foundation

/// The window's sidebar sections. Not called `Section`, which would clash with `SwiftUI.Section`.
public enum SidebarSection: String, CaseIterable, Sendable {
    case projects, sessions, tasks, health, worktrees, folders

    public var title: String {
        switch self {
        case .projects: "Projects"
        case .sessions: "Sessions"
        case .tasks: "Background tasks"
        case .health: "Health"
        case .worktrees: "Worktrees"
        case .folders: "Transcript folders"
        }
    }

    public var group: String {
        switch self {
        case .projects: "Projects"
        case .sessions, .tasks: "Now"
        case .health: "History"
        case .worktrees, .folders: "Cleanup"
        }
    }

    public var systemImage: String {
        switch self {
        case .projects: "book.closed"
        case .sessions: "bubble.left.and.bubble.right"
        case .tasks: "terminal"
        case .health: "heart.text.square"
        case .worktrees: "arrow.triangle.branch"
        case .folders: "folder.badge.minus"
        }
    }
}

/// Where the window should go: a section, optionally a row and a chip.
public struct Route: Equatable, Sendable {
    public var section: SidebarSection
    public var selectedId: String?
    public var chip: String?

    public init(_ section: SidebarSection, selectedId: String? = nil, chip: String? = nil) {
        self.section = section; self.selectedId = selectedId; self.chip = chip
    }

    public init(section: SidebarSection, selectedId: String?, chip: String?) {
        self.init(section, selectedId: selectedId, chip: chip)
    }
}
