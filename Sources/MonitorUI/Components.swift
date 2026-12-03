import SessionMonitorCore
import SwiftUI

public struct MenuBarLabel: View {
    @ObservedObject var store: Store
    public init(store: Store) { self.store = store }

    public var body: some View {
        let b = Badge(store.report)
        HStack(spacing: 2) {
            Image(systemName: b.symbol)
            if !b.title.isEmpty { Text(b.title).monospacedDigit() }
        }
        .onAppear { store.start() }
    }
}

struct StatusDot: View {
    let level: StatusLine.Level
    var body: some View {
        switch level {
        case .loading: ProgressView().controlSize(.small)
        case .clear: Circle().fill(.green).frame(width: 8, height: 8)
        case .waiting: Circle().fill(.orange).frame(width: 8, height: 8)
        case .stuck: Circle().fill(.red).frame(width: 8, height: 8)
        }
    }
}

struct Pill: View {
    let text: String
    let tint: Color
    init(_ text: String, tint: Color) { self.text = text; self.tint = tint }
    var body: some View {
        Text(text).font(.caption2.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Label/value pairs for the detail pane.
struct FactList: View {
    let facts: [Fact]
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(facts) { f in
                GridRow {
                    Text(f.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(f.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
    }
}
