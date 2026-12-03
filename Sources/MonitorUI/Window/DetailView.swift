import SessionMonitorCore
import SwiftUI

struct DetailView: View {
    @ObservedObject var store: Store
    let actions: Actions
    let section: SidebarSection
    let selectedId: String?
    var body: some View {
        Text(Summaries.text(section, store.report) ?? "").foregroundStyle(.secondary)
    }
}
