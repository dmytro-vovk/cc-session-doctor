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

struct ProjectsView: View {
    @ObservedObject var store: Store
    @Binding var selection: String?
    @Binding var projectId: String?
    let filter: String
    let now: Double
    @State private var expanded: Set<String> = []

    var body: some View {
        if let inv = store.inventory {
            let list = ProjectRows.list(inv, report: store.report, resolve: store.resolvedPath)
            HStack(spacing: 0) {
                List(selection: Binding(get: { ProjectRows.effectiveId(projectId, in: list) }, set: { projectId = $0; selection = nil })) {
                    ForEach(list.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { p in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: p.systemImage).foregroundStyle(p.tone.color)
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
                page(inv, id: ProjectRows.effectiveId(projectId, in: list))
            }
        } else {
            ContentUnavailableView { Label("Scanning…", systemImage: "hourglass") }
        }
    }

    @ViewBuilder func page(_ inv: ProjectInventory, id: String?) -> some View {
        if let id, let h = ProjectRows.header(id, inv, report: store.report, resolve: store.resolvedPath) {
            let rows = ProjectRows.page(id, inv, report: store.report, now: now, resolve: store.resolvedPath)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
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
                                rowView(r)
                                if !r.children.isEmpty, r.group != .live ? expanded.contains(r.id) : true {
                                    ForEach(r.children) { rowView($0) }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        } else {
            ContentUnavailableView("No projects found", systemImage: "book.closed")
        }
    }

    func rowView(_ r: ProjectItemRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !r.children.isEmpty, r.group != .live {
                Button { if expanded.contains(r.id) { expanded.remove(r.id) } else { expanded.insert(r.id) } } label: {
                    Image(systemName: expanded.contains(r.id) ? "chevron.down" : "chevron.right").font(.caption2)
                }
                .buttonStyle(.plain)
            }
            Image(systemName: r.systemImage).foregroundStyle(r.tone.color).frame(width: 16)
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
