import AppKit
import SessionMonitorCore
import SwiftUI

/// Facts and read-only actions for the selected row; the section summary (in Projects, the project's README) when nothing is
/// selected or the selected row is gone after a refresh.
struct DetailView: View {
    @ObservedObject var store: Store
    let actions: Actions
    let section: SidebarSection
    let selectedId: String?
    /// The project the Projects page shows; its README fills the pane when no row is selected.
    let projectId: String?
    @State private var note: ActionNote?
    @State private var noteTimer: Task<Void, Never>?

    struct Selected {
        var title: String
        var subtitle: String?
        var facts: [Fact]
        var actions: [RowAction]
    }

    func selected(now: Double) -> Selected? {
        guard let r = store.report, let id = selectedId else { return nil }
        switch section {
        case .projects:
            return store.projectRow(id, now: now)
                .map { Selected(title: $0.title, subtitle: $0.tags.map(\.text).joined(separator: " · "), facts: $0.facts, actions: $0.actions) }
        case .sessions:
            return Rows.sessions(r, now: now).first { $0.id == id }
                .map { Selected(title: $0.title, subtitle: $0.folder, facts: $0.facts, actions: $0.actions) }
        case .tasks:
            return Rows.tasks(r, now: now).first { $0.id == id }
                .map { Selected(title: $0.command, subtitle: $0.session, facts: $0.facts, actions: $0.actions) }
        case .health:
            return Rows.health(r, now: now).first { $0.id == id }
                .map { Selected(title: $0.folder, subtitle: $0.live ? "live" : nil, facts: $0.facts, actions: $0.actions) }
        case .worktrees:
            let rows = Rows.worktrees(r, inventory: store.inventory)
            if let g = WorktreeTree.group(id, in: rows) {
                return Selected(title: g.name, subtitle: Fmt.plural(g.count, "worktree"), facts: g.facts, actions: [])
            }
            return rows.first { $0.id == id }
                .map { Selected(title: $0.title, subtitle: $0.status, facts: $0.facts, actions: $0.actions) }
        case .folders:
            return Rows.folders(r).first { $0.id == id }
                .map { Selected(title: $0.title, subtitle: $0.state, facts: $0.facts, actions: $0.actions) }
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            if let s = selected(now: ctx.date.timeIntervalSince1970) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.headline).textSelection(.enabled)
                            if let sub = s.subtitle { Text(sub).foregroundStyle(.secondary) }
                        }
                        FactList(facts: s.facts)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(s.actions) { a in
                                if case .shell = a { TerminalButton { run(a) } } else { Button(a.title) { run(a) } }
                                if let n = note, n.matches(section: section, rowId: selectedId, actionId: a.id) {
                                    Text(n.text).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if section == .projects, let projectId, case .loaded(let doc)? = store.readme(for: projectId) {
                ReadmeView(doc: doc).id(projectId) // another project's README starts at the top
            } else {
                Text(Summaries.text(section, store.report) ?? "")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: selectedId) { note = nil }
        .onChange(of: section) { note = nil }
        .onDisappear { noteTimer?.cancel(); noteTimer = nil; note = nil } // no timer left to clear it
    }

    func run(_ a: RowAction) {
        let ok = a.perform(with: actions)
        guard let id = selectedId else { return }
        let next = ActionNote.after(a, ok: ok, section: section, rowId: id, current: note)
        guard next?.token != note?.token else { return } // unchanged: its timer keeps running
        noteTimer?.cancel()
        noteTimer = nil
        note = next
        guard let n = next else { return }
        noteTimer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            if note?.token == n.token { note = nil } // a newer note keeps its own full 3 s
        }
    }
}

/// "Open in <terminal>", with the other installed terminals in its menu; a pick from the menu is remembered.
struct TerminalButton: View {
    let open: () -> Void
    @AppStorage(Terminals.defaultsKey) private var stored = ""

    var body: some View {
        let installed = Terminals.installed { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        let current = Terminals.preferred(stored: stored, installed: installed)
        let others = installed.filter { $0 != current }
        let title = "Open in \(current?.name ?? "Terminal")"
        if others.isEmpty {
            Button(title, action: open)
        } else {
            Menu {
                ForEach(others) { t in
                    Button("Open in \(t.name)") { stored = t.bundleId; open() }
                }
            } label: { Text(title) } primaryAction: { open() }
            .fixedSize()
        }
    }
}
