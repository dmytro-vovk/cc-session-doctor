import SessionMonitorCore
import SwiftUI

/// Each section's filter text and chip, kept while the reader moves between sections.
@MainActor @Observable public final class SectionFilters {
    var text: [SidebarSection: String] = [:]
    var chip: [SidebarSection: String] = [:]
    public init() {}
}

public struct MainWindow: View {
    @ObservedObject var store: Store
    let actions: Actions
    @AppStorage("window.section") private var section: SidebarSection = .sessions
    @State private var selection: String?
    /// The details inspector on the right; hidden or shown from the toolbar, remembered.
    @AppStorage("window.details") private var showDetails = true
    @State private var clockStart = Date()
    /// Ticks and expanded rows of the Projects page. Kept here, not in the page: SwiftUI drops the page's
    /// views when the window closes, and this view stays alive.
    @State private var pageState: ProjectsPageState
    /// The tables' sort orders, kept here for the same reason.
    @State private var orders: TableOrders
    @State private var filters: SectionFilters
    /// Open projects of the Worktrees table, kept here for the same reason.
    @State private var expansion: WorktreeExpansion
    /// The shown section's filter text and chip.
    private var filter: String { filters.text[section] ?? "" }
    private var chip: String { filters.chip[section] ?? "all" }
    private let initial: Route?
    private let initialProject: String?
    private let initialTick: String?
    @AppStorage("window.project") private var storedProject = ""
    private var projectBinding: Binding<String?> {
        Binding(get: { storedProject.isEmpty ? nil : storedProject }, set: { storedProject = $0 ?? "" })
    }

    /// `section`/`selectedId` are for snapshots; the app opens it without them.
    public init(store: Store, actions: Actions, section: SidebarSection? = nil, selectedId: String? = nil, projectId: String? = nil,
                tick: String? = nil, pageState: ProjectsPageState = ProjectsPageState(), orders: TableOrders = TableOrders(), filters: SectionFilters = SectionFilters(),
                expansion: WorktreeExpansion = WorktreeExpansion()) {
        self.store = store
        _filters = State(initialValue: filters)
        _expansion = State(initialValue: expansion)
        _pageState = State(initialValue: pageState)
        _orders = State(initialValue: orders)
        self.actions = actions
        initial = section.map { Route($0, selectedId: selectedId) }
        initialProject = projectId
        initialTick = tick
    }

    public var body: some View {
        // Two columns, so the table is the column that takes any extra width when the window grows; the
        // details sit in a fixed-width inspector beside it (a third split column would take it instead).
        NavigationSplitView {
            sidebar
        } detail: {
            // A fixed start: `.now` here restarted the clock on every window update, so the page was rebuilt each
            // time. Ages refresh every minute and with every scan, as before.
            Group {
                if store.windowShown {
                    TimelineView(.periodic(from: clockStart, by: 60)) { ctx in
                        content(now: max(ctx.date, store.lastFastScan ?? .distantPast).timeIntervalSince1970)
                    }
                }
            }
            .id(section)
            .frame(minWidth: 420)
        }
        .inspector(isPresented: $showDetails) {
            Group { if store.windowShown { DetailView(store: store, actions: actions, section: section, selectedId: selection,
                                                      projectId: section == .projects ? store.projectList().flatMap { ProjectRows.effectiveId(storedProject, in: $0) } : nil) } }
                .inspectorColumnWidth(min: 240, ideal: Self.detailsWidth, max: 440)
        }
        .navigationTitle(section.title)
        .toolbar { toolbar }
        .searchable(text: Binding(get: { filter }, set: { filters.text[section] = $0 }), placement: .toolbar, prompt: "Filter")
        .onAppear {
            store.windowShown = true
            if let initialProject { storedProject = initialProject }
            if let initial { apply(initial) } else if let r = store.takeRoute() { apply(r) }
        }
        .onChange(of: store.routeID) { if let r = store.takeRoute() { apply(r) } }
        .onDisappear { store.windowShown = false }
        .onChange(of: section) { orders.reset() } // switching section restores each table's default order
        // Toggles made while filtering last only as long as the filter.
        .onChange(of: WorktreeExpansion.isFiltering(filters.text[.worktrees] ?? "")) { _, on in
            if !on { expansion.filterCleared() }
        }
        // State restoration is off for this scene (it would reopen the window at launch), so the
        // frame is restored and autosaved by name. Not for snapshots: they use their own window.
        .background { if initial == nil { FrameAutosave(name: "CCSessionMonitor.main") } }
    }

    /// Ideal width of the details inspector.
    static let detailsWidth: CGFloat = 300

    func apply(_ route: Route) {
        // A row or chip the section no longer has is dropped, not left armed.
        let r = route.resolved(in: store.report, now: Date().timeIntervalSince1970)
        section = r.section
        filters.text[r.section] = ""
        filters.chip[r.section] = r.chip ?? "all"
        selection = r.selectedId
        // A routed worktree inside a collapsed project would be dropped as not shown.
        if r.section == .worktrees, let id = r.selectedId,
           let w = store.report.map(Rows.worktrees)?.first(where: { $0.id == id }) {
            expansion.reveal(repo: w.repo)
        }
    }

    var sidebar: some View {
        List(selection: Binding(get: { section }, set: { s in
            // Only a real change of section resets the selection; each section keeps its filter and chip.
            guard let s, s != section else { return }
            selection = nil
            section = s
        })) {
            ForEach(["Projects", "Now", "History", "Cleanup"], id: \.self) { group in
                SwiftUI.Section(header: Text(group)) {
                    ForEach(SidebarSection.allCases.filter { $0.group == group }, id: \.self) { s in
                        let b = Summaries.badge(s, store.report)
                        Label(s.title, systemImage: s.systemImage)
                            .badge(b.label.map { Text($0).foregroundStyle(b.alert ? .red : .secondary) })
                            .tag(s)
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 200)
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 6) {
                Text(!store.windowShown ? ""
                     : section == .projects
                     ? (store.projectList().flatMap { ProjectRows.effectiveId(storedProject, in: $0) }
                        .flatMap { store.projectHeader($0)?.summary } ?? "")
                     : (Summaries.text(section, store.report) ?? "")).foregroundStyle(.secondary)
                if store.fullScanning, [.worktrees, .folders].contains(section), let at = store.lastFullScan {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text("· as of \(Fmt.duration(ctx.date.timeIntervalSince(at))) ago").foregroundStyle(.tertiary)
                    }
                }
            }
        }
        ToolbarItem {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(store.lastFastScan.map { "updated \(Fmt.duration(ctx.date.timeIntervalSince($0))) ago" } ?? "")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
            }
        }
        ToolbarItem {
            Button { store.refreshFull() } label: {
                if store.fullScanning { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .help("Full rescan").disabled(store.fullScanning)
        }
        ToolbarItem {
            Button { showDetails.toggle() } label: { Image(systemName: "sidebar.trailing") }
                .help(showDetails ? "Hide details" : "Show details")
        }
    }

    @ViewBuilder func content(now: Double) -> some View {
        if let r = store.report {
            switch section {
            case .projects: ProjectsView(store: store, selection: $selection, projectId: projectBinding, filter: filter, now: now,
                                         initialTick: initialTick, pageState: pageState)
            case .sessions: table(Rows.sessions(r, now: now), chips: []) { SessionsTable(rows: $0, selection: $selection, order: Bindable(orders).sessions) }
            case .tasks: table(Rows.tasks(r, now: now), chips: []) { TasksTable(rows: $0, selection: $selection, order: Bindable(orders).tasks) }
            case .health:
                let rows = Rows.health(r, now: now)
                table(rows, chips: Chips.health(rows)) { HealthTable(rows: $0, selection: $selection, order: Bindable(orders).health) }
            case .worktrees:
                if r.leftovers == nil { scanning } else {
                    let rows = Rows.worktrees(r)
                    let filtering = WorktreeExpansion.isFiltering(filter)
                    let open = { (g: WorktreeGroup) in expansion.isExpanded(g, filtering: filtering) }
                    table(rows, chips: Chips.worktrees(rows), visibleIds: { shown in
                        WorktreeTree.visibleIds(WorktreeTree.groups(shown, all: rows, order: orders.worktrees), expanded: open)
                    }) { shown in
                        WorktreesTable(groups: WorktreeTree.groups(shown, all: rows, order: orders.worktrees),
                                       selection: $selection, order: Bindable(orders).worktrees,
                                       isExpanded: { g in Binding(get: { open(g) },
                                                                  set: { expansion.set(g, expanded: $0, filtering: filtering) }) })
                    }
                }
            case .folders:
                if r.leftovers == nil { scanning } else {
                    let rows = Rows.folders(r)
                    table(rows, chips: Chips.folders(rows)) { FoldersTable(rows: $0, selection: $selection, order: Bindable(orders).folders) }
                }
            }
        } else {
            scanning
        }
    }

    var scanning: some View { ScanningView() }

    /// Chips, then the table of rows that pass filter and chip, or an empty state.
    @ViewBuilder func table<Row: FilterableRow & Identifiable, T: View>(_ rows: [Row], chips: [Chip],
                                                                        visibleIds: (([Row]) -> [String])? = nil,
                                                                        @ViewBuilder _ make: ([Row]) -> T) -> some View
    where Row.ID == String {
        // A dynamic chip that vanished after a refresh falls back to "all".
        let active = Chip.active(chip, in: chips)
        let shown = rows.filter { $0.matches(filter) && ((($0 as? any ChipRow)?.shown(in: active)) ?? true) }
        // Rows on screen: a collapsed project's worktrees are not, so their selection is dropped.
        let shownIds = visibleIds?(shown) ?? shown.map(\.id)
        VStack(spacing: 0) {
            ChipBar(chips: chips, selected: Binding(get: { active }, set: { filters.chip[section] = $0 }))
            // The table stays mounted so its sort order survives an empty filter result.
            make(shown)
                .overlay {
                    if let empty = emptyState(total: rows.count, shown: shown.count, filter: filter, section: section, report: store.report) {
                        ContentUnavailableView(empty, systemImage: section.systemImage)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(nsColor: .windowBackgroundColor))
                    }
                }
        }
        // Also on show: a chip that vanished while the section was not shown is dropped, not kept to come back.
        .onChange(of: active, initial: true) { if filters.chip[section] != active { filters.chip[section] = active } }
        .onChange(of: shownIds) { selection = Selection.kept(selection, shownIds: shownIds) }
    }
}

/// Restores the host window's frame from UserDefaults and keeps saving it under `name`.
private struct FrameAutosave: NSViewRepresentable {
    let name: String

    final class Probe: NSView {
        var name = ""
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.frameAutosaveName != name else { return }
            window.setFrameUsingName(name)
            window.setFrameAutosaveName(name)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.name = name
        return v
    }

    func updateNSView(_ nsView: Probe, context: Context) {}
}

/// Placeholder while a scan the view needs is still running: a spinner, so the wait reads as work in progress.
struct ScanningView: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Scanning…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
