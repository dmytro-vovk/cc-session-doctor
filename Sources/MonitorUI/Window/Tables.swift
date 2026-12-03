import SessionMonitorCore
import SwiftUI

/// Chips above a table. Hidden when there are none.
struct ChipBar: View {
    let chips: [Chip]
    @Binding var selected: String
    var body: some View {
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(chips) { c in
                    Button { selected = c.id } label: {
                        Text(c.id == "all" ? c.title : "\(c.title) \(c.count)")
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(selected == c.id ? Color.secondary.opacity(0.2) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            }
            .font(.callout)
            .padding(.top, 8).padding(.bottom, 4)
        }
    }
}

/// Empty and no-match states; nil when there are rows to show.
func emptyState(total: Int, shown: Int, filter: String, section: SidebarSection) -> String? {
    if total == 0 { return Summaries.emptyText(section) }
    if shown == 0 { return filter.isEmpty ? "Nothing matches this chip" : "Nothing matches “\(filter)”" }
    return nil
}

struct SessionsTable: View {
    let rows: [SessionRow]
    @Binding var selection: String?
    @State private var order = SessionRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Session", sortUsing: ColumnComparator<SessionRow>(.session)) { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.title).lineLimit(1)
                    Text(r.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            TableColumn("Status", sortUsing: ColumnComparator<SessionRow>(.status)) { r in
                Pill(r.status, tint: r.status == "waiting" ? .orange : r.status == "busy" ? .green : .secondary)
            }.width(80)
            TableColumn("For", sortUsing: ColumnComparator<SessionRow>(.statusAge)) { r in
                Text(r.forText).monospacedDigit()
            }.width(60)
            TableColumn("Context", sortUsing: ColumnComparator<SessionRow>(.context)) { r in
                Text(r.contextText).monospacedDigit()
            }.width(70)
            TableColumn("Flags", sortUsing: ColumnComparator<SessionRow>(.flags)) { r in Text(r.flagsText) }.width(50)
        }
    }
}

struct TasksTable: View {
    let rows: [TaskRow]
    @Binding var selection: String?
    @State private var order = TaskRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Command", sortUsing: ColumnComparator<TaskRow>(.command)) { r in
                Text(r.command).font(.system(.body, design: .monospaced)).lineLimit(1)
            }
            TableColumn("Session", sortUsing: ColumnComparator<TaskRow>(.session)) { r in Text(r.session).lineLimit(1) }
            TableColumn("State", sortUsing: ColumnComparator<TaskRow>(.state)) { r in
                Pill(r.state.rawValue, tint: r.state == .stuck ? .red : r.state == .running ? .green : .secondary)
            }.width(80)
            TableColumn("Age", sortUsing: ColumnComparator<TaskRow>(.age)) { r in Text(r.ageText).monospacedDigit() }
                .width(60)
            TableColumn("Output idle", sortUsing: ColumnComparator<TaskRow>(.outputIdle)) { r in
                Text(r.outputIdleText).monospacedDigit()
            }.width(80)
        }
    }
}

struct HealthTable: View {
    let rows: [HealthRow]
    @Binding var selection: String?
    @State private var order = HealthRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Folder", sortUsing: ColumnComparator<HealthRow>(.folder)) { r in Text(r.folder).lineLimit(1) }
            TableColumn("Live", sortUsing: ColumnComparator<HealthRow>(.live)) { r in
                if r.live { Pill("live", tint: .blue) }
            }.width(50)
            TableColumn("Last activity", sortUsing: ColumnComparator<HealthRow>(.lastActivity)) { r in
                Text(r.lastActivityText).monospacedDigit()
            }.width(90)
            TableColumn("Flags", sortUsing: ColumnComparator<HealthRow>(.flags)) { r in
                Text(r.flagsText).lineLimit(2).foregroundStyle(.secondary)
            }
        }
    }
}

struct WorktreesTable: View {
    let rows: [WorktreeRow]
    @Binding var selection: String?
    @State private var order = WorktreeRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Worktree", sortUsing: ColumnComparator<WorktreeRow>(.worktree)) { r in Text(r.title).lineLimit(1) }
            TableColumn("Status", sortUsing: ColumnComparator<WorktreeRow>(.status)) { r in
                Pill(r.status, tint: r.isSafe ? .green : .orange)
            }.width(140)
            TableColumn("Size", sortUsing: ColumnComparator<WorktreeRow>(.size)) { r in
                Text(r.sizeText).monospacedDigit()
            }.width(80)
            TableColumn("Modified", sortUsing: ColumnComparator<WorktreeRow>(.modified)) { r in
                Text(r.modifiedText).monospacedDigit()
            }.width(70)
        }
    }
}

struct FoldersTable: View {
    let rows: [FolderRow]
    @Binding var selection: String?
    @State private var order = FolderRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Folder", sortUsing: ColumnComparator<FolderRow>(.folder)) { r in Text(r.title).lineLimit(1) }
            TableColumn("State", sortUsing: ColumnComparator<FolderRow>(.state)) { r in
                Pill(r.state, tint: r.state == "gone" ? .orange : .secondary)
            }.width(100)
            TableColumn("Size", sortUsing: ColumnComparator<FolderRow>(.size)) { r in
                Text(r.sizeText).monospacedDigit()
            }.width(80)
            TableColumn("Last modified", sortUsing: ColumnComparator<FolderRow>(.modified)) { r in
                Text(r.modifiedText)
            }.width(110)
        }
    }
}
