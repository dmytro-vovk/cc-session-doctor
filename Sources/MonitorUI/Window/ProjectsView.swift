import SessionMonitorCore
import SwiftUI

extension Tone {
    var color: Color {
        switch self {
        case .open: .green
        case .done: .purple
        case .attention: .orange
        case .broken: .red
        case .idle: .secondary
        }
    }
}

/// A tag as wide as its text.
struct TagView: View {
    let tag: Tag
    var body: some View {
        Text(tag.text).font(.caption2.weight(.medium)).lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4).padding(.vertical, 1)
            .foregroundStyle(tag.tone.color)
            .background(tag.tone.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// What the reader ticked and expanded on the Projects page.
@MainActor @Observable public final class ProjectsPageState {
    var ticked: Set<String> = []
    var expanded: Set<String> = []
    public init() {}
}

struct ProjectsView: View {
    @ObservedObject var store: Store
    @Binding var selection: String?
    @Binding var projectId: String?
    let filter: String
    let now: Double
    /// Snapshots only: "all-safe" ticks what "Select all safe" would.
    var initialTick: String? = nil
    /// Owned by the window, so it outlives this view when the window closes.
    var pageState = ProjectsPageState()
    private var ticked: Set<String> {
        get { pageState.ticked }
        nonmutating set { pageState.ticked = newValue }
    }
    private var expanded: Set<String> {
        get { pageState.expanded }
        nonmutating set { pageState.expanded = newValue }
    }
    @State private var request: RemovalRequest?

    var body: some View {
        if let inv = store.inventory, let list = store.projectList() {
            let current = ProjectRows.effectiveId(projectId, in: list)
            HStack(spacing: 0) {
                List(selection: Binding(get: { current }, set: { projectId = $0; selection = nil })) {
                    ForEach(list.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { p in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: p.systemImage).foregroundStyle(p.tone.color).help(p.iconHelp)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.name).lineLimit(1)
                                Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .tag(p.id)
                    }
                }
                .frame(width: 230)
                Divider()
                page(inv, id: current)
            }
            .onChange(of: current) { ticked = [] } // a selection belongs to one page
            .sheet(item: $request) { r in
                RemovalSheet(store: store, request: r) { results in
                    request = nil
                    if results != nil { ticked = [] } // Cancel keeps the ticks
                }
            }
        } else {
            ScanningView()
        }
    }

    @ViewBuilder func page(_ inv: ProjectInventory, id: String?) -> some View {
        if let id, let h = store.projectHeader(id), let pg = store.projectPage(id, now: now) {
            let rows = pg.rows, rem = pg.removables
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) { // lazy: only rows on screen are laid out (a long page froze the window)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(h.title).font(.title3.weight(.semibold)).lineLimit(1).fixedSize()
                        Spacer(minLength: 8)
                        Text(h.summary).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    if let p = h.path {
                        Text(Fmt.path(p)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer().frame(height: 6)
                    ForEach(ProjectGroup.allCases, id: \.self) { g in
                        let gr = rows.filter { $0.group == g }
                        if !gr.isEmpty {
                            Text(g.title).font(.caption).foregroundStyle(.tertiary).padding(.top, 12).padding(.bottom, 2)
                            ForEach(gr) { r in
                                rowView(r, rem)
                                if !r.children.isEmpty, r.group != .live ? expanded.contains(r.id) : true {
                                    ForEach(r.children) { rowView($0, rem) }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .safeAreaInset(edge: .bottom) {
                if !rem.isEmpty { bar(rem, rows: rows, defaultName: inv.projects.first { $0.id == id }?.defaultName) }
            }
            .onAppear {
                if initialTick == "all-safe" { ticked = RemovalSelection.allSafe(rem) }
                // Reopened: a row that stopped being removable while the window was closed loses its tick.
                else { ticked.formIntersection(rem.keys) }
            }
            // A row that stops being removable (session went live, worktree got blocked) loses its tick for good.
            .onChange(of: Set(rem.keys)) { _, keys in ticked.formIntersection(keys) }
        } else {
            ContentUnavailableView("No projects found", systemImage: "book.closed")
        }
    }

    func bar(_ rem: [String: Removable], rows: [ProjectItemRow], defaultName: String?) -> some View {
        let sel = ticked.filter { rem[$0] != nil }
        let label = Text(sel.isEmpty ? "Nothing selected" : "\(RemovalSelection.count(sel, rem)) selected · \(Fmt.bytes(RemovalSelection.bytes(sel, rem)))")
            .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
        let buttons = HStack(spacing: 10) {
            Button("Select all safe") { ticked = RemovalSelection.allSafe(rem) }
            Button("Review and move to Trash…") {
                let order = rows.flatMap { [$0.id] + $0.children.map(\.id) } // page order
                request = RemovalRequest(items: order.filter(sel.contains).compactMap { id in rem[id].map { (row: id, item: $0.item) } },
                                         defaultName: defaultName, count: RemovalSelection.count(sel, rem))
            }
            .disabled(sel.isEmpty)
        }
        .fixedSize()
        // One line when it fits; in a narrow page the count goes above the buttons (neither wraps nor truncates).
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { label; Spacer(); buttons }
            VStack(alignment: .leading, spacing: 6) { label; HStack { Spacer(minLength: 0); buttons } }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.bar)
    }

    /// The tooltip of a group row's expand chevron.
    static func expandHelp(expanded: Bool, count: Int) -> String { "\(expanded ? "Hide" : "Show") the \(Fmt.plural(count, "row")) inside" }

    /// The tooltip of a removable row's checkbox.
    static func tickHelp(_ item: RemovalItem) -> String {
        if case .branch = item { return "Select to delete this branch" } // a ref, not a file: nothing goes to the Trash
        return "Select to move to the Trash"
    }

    /// A row's checkbox; a group row's ticks its tickable children. Other rows keep the space so icons line up.
    @ViewBuilder func checkbox(_ r: ProjectItemRow, _ rem: [String: Removable]) -> some View {
        let kids = r.children.map(\.id).filter { rem[$0] != nil }
        if rem[r.id] != nil {
            Toggle("", isOn: Binding(get: { ticked.contains(r.id) },
                                     set: { _ in ticked = RemovalSelection.toggle(r.id, in: ticked, rem) }))
                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Select \(r.title)")
                .help(rem[r.id].map { Self.tickHelp($0.item) } ?? "")
        } else if !kids.isEmpty {
            Toggle("", isOn: Binding(get: { kids.allSatisfy(ticked.contains) },
                                     set: { _ in ticked = RemovalSelection.toggleGroup(kids, in: ticked, rem) }))
                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Select all of \(r.title)")
                .help("Select everything inside")
        } else if !rem.isEmpty {
            Color.clear.frame(width: 14, height: 1)
        }
    }

    func rowView(_ r: ProjectItemRow, _ rem: [String: Removable]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            checkbox(r, rem)
            if !r.children.isEmpty, r.group != .live {
                Button { if expanded.contains(r.id) { expanded.remove(r.id) } else { expanded.insert(r.id) } } label: {
                    Image(systemName: expanded.contains(r.id) ? "chevron.down" : "chevron.right").font(.caption2)
                }
                .buttonStyle(.plain)
                .help(Self.expandHelp(expanded: expanded.contains(r.id), count: r.children.count))
            }
            Image(systemName: r.systemImage).foregroundStyle(r.tone.color).frame(width: 16).help(r.iconHelp)
            // Space goes to the detail first (fixed), then the title, then whole tags.
            Text(r.title).lineLimit(1).layoutPriority(1)
            // Whole tags only: as many as fit, in order (all of them are listed in the details inspector).
            ViewThatFits(in: .horizontal) {
                ForEach((0...r.tags.count).reversed(), id: \.self) { n in
                    HStack(spacing: 8) { ForEach(r.tags.prefix(n), id: \.self) { TagView(tag: $0) } }
                }
            }
            Spacer(minLength: 8)
            Text(r.detail).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .truncationMode(.middle)
                // Sizes and ages never truncate; a live row's folder path does (its status tag matters more).
                .fixedSize(horizontal: r.group != .live, vertical: false)
        }
        .padding(.vertical, 4)
        .padding(.leading, r.indent ? 24 : 0)
        .contentShape(Rectangle())
        .background(selection == r.id ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .onTapGesture { selection = r.id }
        .overlay(alignment: .bottom) { Divider().opacity(r.indent ? 0 : 1) }
    }
}
