import AppKit
import Testing
@testable import MonitorUI

@Suite struct WindowLayoutTests {
    @MainActor @Test func dockIconOnlyWhileTheWindowIsOpen() {
        #expect(DockPresence.policy(windowOpen: true) == .regular)
        #expect(DockPresence.policy(windowOpen: false) == .accessory)
    }
}
