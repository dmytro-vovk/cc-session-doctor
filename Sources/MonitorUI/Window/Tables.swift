import SessionMonitorCore
import SwiftUI

/// Chips above a table. Hidden when there are none.
struct ChipBar: View {
    let chips: [Chip]
    @Binding var selected: String
    var body: some View {
        if !chips.isEmpty {
            // Wraps onto more lines rather than scrolling: a sideways scroll hid the last chips.
            ChipFlow(spacing: 6, lineSpacing: 4) {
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
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .font(.callout)
            .padding(.top, 8).padding(.bottom, 4)
        }
    }
}

/// Lays subviews out left to right, starting a new line when the next one would not fit.
struct ChipFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    /// Origin of each subview and the total size, for a given width.
    static func frames(_ sizes: [CGSize], width: CGFloat, spacing: CGFloat, lineSpacing: CGFloat)
        -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in sizes {
            if x > 0, x + s.width > width { x = 0; y += lineHeight + lineSpacing; lineHeight = 0 }
            origins.append(CGPoint(x: x, y: y))
            maxX = max(maxX, x + s.width) // the same sum the wrap test uses, so this width fits exactly
            x += s.width + spacing
            lineHeight = max(lineHeight, s.height)
        }
        return (origins, CGSize(width: maxX, height: sizes.isEmpty ? 0 : y + lineHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return Self.frames(sizes, width: proposal.width ?? .infinity, spacing: spacing, lineSpacing: lineSpacing).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let f = Self.frames(sizes, width: bounds.width, spacing: spacing, lineSpacing: lineSpacing)
        for (i, v) in subviews.enumerated() {
            v.place(at: CGPoint(x: bounds.minX + f.origins[i].x, y: bounds.minY + f.origins[i].y),
                    proposal: ProposedViewSize(sizes[i]))
        }
    }
}

/// Empty and no-match states; nil when there are rows to show.
func emptyState(total: Int, shown: Int, filter: String, section: SidebarSection, report: Report? = nil) -> String? {
    if total == 0 { return Summaries.emptyText(section, report) }
    let f = filter.trimmingCharacters(in: .whitespaces) // as `matches` reads it
    if shown == 0 { return f.isEmpty ? "Nothing matches this chip" : "Nothing matches “\(f)”" }
    return nil
}

/// Each table's sort order. Kept by the window, not the tables: SwiftUI drops the tables' views when
/// the window closes, and the window stays alive.
@MainActor @Observable public final class TableOrders {
    var sessions = SessionRow.defaultOrder
    var tasks = TaskRow.defaultOrder
    var health = HealthRow.defaultOrder
    var worktrees = WorktreeNode.defaultOrder
    var folders = FolderRow.defaultOrder
    public init() {}

    /// Switching section restores each table's default order.
    func reset() {
        sessions = SessionRow.defaultOrder; tasks = TaskRow.defaultOrder; health = HealthRow.defaultOrder
        worktrees = WorktreeNode.defaultOrder; folders = FolderRow.defaultOrder
    }
}

struct SessionsTable: View {
    let rows: [SessionRow]
    @Binding var selection: String?
    @Binding var order: [ColumnComparator<SessionRow>]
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
    @Binding var order: [ColumnComparator<TaskRow>]
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Command", sortUsing: ColumnComparator<TaskRow>(.command)) { r in
                Text(r.command).font(.system(.body, design: .monospaced)).lineLimit(1)
            }
            TableColumn("Session", sortUsing: ColumnComparator<TaskRow>(.session)) { r in Text(r.sessionText).lineLimit(1) }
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
    @Binding var order: [ColumnComparator<HealthRow>]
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

/// Worktrees under their project. `groups` come sorted (`WorktreeTree.groups`); the table only reports clicks on
/// its headers through `order`.
struct WorktreesTable: View {
    let groups: [WorktreeGroup]
    @Binding var selection: String?
    @Binding var order: [ColumnComparator<WorktreeNode>]
    let isExpanded: (WorktreeGroup) -> Binding<Bool>
    var body: some View {
        Table(of: WorktreeNode.self, selection: $selection, sortOrder: $order) {
            TableColumn("Worktree", sortUsing: ColumnComparator<WorktreeNode>(.worktree)) { n in
                switch n {
                case let .project(g):
                    (Text(g.name).fontWeight(.semibold) + Text(" (\(g.count))").foregroundStyle(.secondary)).lineLimit(1)
                case let .worktree(w): Text(w.name).lineLimit(1)
                }
            }
            TableColumn("Status", sortUsing: ColumnComparator<WorktreeNode>(.status)) { n in
                switch n {
                case let .project(g): Pill(g.statusText, tint: g.allSafe ? .green : .orange)
                case let .worktree(w): Pill(w.status, tint: w.isSafe ? .green : w.status == "merged" ? .purple : .orange)
                }
            }.width(140)
            TableColumn("Size", sortUsing: ColumnComparator<WorktreeNode>(.size)) { n in
                switch n {
                case let .project(g): Text(g.sizeText).monospacedDigit()
                case let .worktree(w): Text(w.sizeText).monospacedDigit()
                }
            }.width(80)
            TableColumn("Modified", sortUsing: ColumnComparator<WorktreeNode>(.modified)) { n in
                switch n {
                case let .project(g): Text(g.modifiedText).monospacedDigit()
                case let .worktree(w): Text(w.modifiedText).monospacedDigit()
                }
            }.width(70)
        } rows: {
            ForEach(groups) { g in
                DisclosureTableRow(WorktreeNode.project(g), isExpanded: isExpanded(g)) {
                    ForEach(g.children) { w in TableRow(WorktreeNode.worktree(w)) }
                }
            }
        }
    }
}

struct FoldersTable: View {
    let rows: [FolderRow]
    @Binding var selection: String?
    @Binding var order: [ColumnComparator<FolderRow>]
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
