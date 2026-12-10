import SessionMonitorCore
import SwiftUI

/// A project's README in the details pane, when no row of its page is selected.
struct ReadmeView: View {
    let doc: ReadmeDoc

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text(doc.fileName).font(.caption).foregroundStyle(.secondary)
                ForEach(Array(doc.blocks.enumerated()), id: \.offset) { _, b in block(b) }
                if doc.truncated {
                    Text("README truncated at \(Readme.maxBytes / 1024) KB").font(.caption).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder func block(_ b: MarkdownBlock) -> some View {
        switch b {
        case .heading(let level, let t):
            Text(t).font(level == 1 ? .title2 : level == 2 ? .title3 : .headline).bold().padding(.top, 4)
        case .paragraph(let t):
            Text(t).fixedSize(horizontal: false, vertical: true)
        case .item(let marker, let depth, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(.secondary)
                Text(t).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 14)
        case .code(let s):
            ScrollView(.horizontal) {
                Text(s).font(.system(.callout, design: .monospaced)).padding(8)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .quote(let t):
            Text(t).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
        case .rule:
            Divider()
        }
    }
}
