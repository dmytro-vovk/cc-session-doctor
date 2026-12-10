import Testing
@testable import MonitorUI

@MainActor @Suite struct TerminalsTests {
    @Test func installedKeepsTheKnownOrder() {
        let have: Set = ["com.googlecode.iterm2", "com.apple.Terminal"]
        #expect(Terminals.installed { have.contains($0) }.map(\.name) == ["Terminal", "iTerm"])
    }

    @Test func preferredIsTheStoredOneWhileInstalled() {
        let inst = Terminals.installed { ["com.googlecode.iterm2", "com.apple.Terminal"].contains($0) }
        #expect(Terminals.preferred(stored: "com.googlecode.iterm2", installed: inst)?.name == "iTerm")
        #expect(Terminals.preferred(stored: "com.mitchellh.ghostty", installed: inst)?.name == "Terminal")
        #expect(Terminals.preferred(stored: nil, installed: inst)?.name == "Terminal")
        #expect(Terminals.preferred(stored: nil, installed: []) == nil)
    }

    @Test func worktreeRowOffersAShell() {
        let r = WorktreeRow(id: "/tmp/p/mail/.claude/worktrees/a", title: "mail › a", repo: "/tmp/p/mail", branch: nil,
                            blockers: [], dirty: 0, ahead: 0, secretLike: [], liveSession: false, size: 1, ageDays: 1)
        #expect(r.actions.contains(.shell("Open in Terminal", path: r.id)))
    }

    @Test func shellRunsThroughActions() {
        let a = FakeActions(existing: ["/tmp/x"])
        #expect(RowAction.shell("Open in Terminal", path: "/tmp/x").perform(with: a))
        #expect(a.shells == ["/tmp/x"])
        #expect(!RowAction.shell("Open in Terminal", path: "/tmp/gone").perform(with: a)) // "No longer exists"
    }
}
