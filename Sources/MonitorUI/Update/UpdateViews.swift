import AppKit
import SwiftUI

/// "Update available: vX.Y.Z", a row above the popover footer. Opens the site.
struct UpdateRow: View {
    @ObservedObject var updates: UpdateChecker

    var body: some View {
        if let title = updates.rowTitle {
            Divider()
            Button { NSWorkspace.shared.open(AppLinks.website) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.tint).frame(width: 18)
                    Text(title).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
    }
}

/// The gear menu's update items: the toggle, "Check now" and a status line.
struct UpdateMenuItems: View {
    @ObservedObject var updates: UpdateChecker

    var body: some View {
        Toggle("Check for updates", isOn: $updates.enabled)
        if updates.enabled && updates.canCheck {
            Button("Check now") { updates.checkNow() }.disabled(!updates.canCheckNow)
        }
        if let text = updates.statusText { Text(text) }
    }
}
