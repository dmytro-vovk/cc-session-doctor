import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@MainActor final class FakeActions: Actions {
    var existing: Set<String>
    var revealed: [String] = []
    var copied: [String] = []
    var shells: [String] = []
    init(existing: Set<String> = []) { self.existing = existing }
    func reveal(_ path: String) -> Bool {
        guard existing.contains(path) else { return false }
        revealed.append(path)
        return true
    }
    func copy(_ text: String) { copied.append(text) }
    func openInTerminal(_ path: String) -> Bool {
        guard existing.contains(path) else { return false }
        shells.append(path)
        return true
    }
}

@Suite struct SummaryTests {
    @Test func perSectionSummariesFromTheSampleReport() {
        let r = SampleReports.attention(now: 10_000)
        #expect(Summaries.text(.sessions, r) == "4 live · 1 waiting")
        #expect(Summaries.text(.tasks, r) == "2 open · 1 stuck")
        #expect(Summaries.text(.health, r) == "5 flagged · 2 live")
        let gb = Fmt.bytes(r.leftovers!.worktreeBytes), safe = Fmt.bytes(r.leftovers!.safeWorktreeBytes)
        #expect(Summaries.text(.worktrees, r) == "6 · \(gb) · 3 safe (\(safe))")
        #expect(Summaries.text(.folders, r) == "2 gone · \(Fmt.bytes(r.leftovers!.goneFolderBytes)) · 1 undetermined")
        #expect(Summaries.text(.worktrees, report()) == nil) // leftovers not scanned
        #expect(Summaries.text(.sessions, nil) == nil)
    }

    @Test func badgesHideZeroAndOnlyStuckTasksAlert() {
        let r = SampleReports.attention(now: 10_000)
        #expect(Summaries.badge(.tasks, r) == SidebarBadge(count: 2, alert: true))
        #expect(Summaries.badge(.sessions, r) == SidebarBadge(count: 4, alert: false))
        #expect(Summaries.badge(.folders, r) == SidebarBadge(count: 2, alert: false)) // gone only
        #expect(Summaries.badge(.tasks, SampleReports.clear(now: 10_000)).alert == false)
        #expect(Summaries.badge(.worktrees, report()) == SidebarBadge(count: 0, alert: false))
    }

    @Test func emptyTexts() {
        #expect(SidebarSection.allCases.map(Summaries.emptyText) == [
            "No projects found", "No live sessions", "No open background tasks", "No flagged sessions", "No worktrees",
            "No transcript folders for deleted directories"])
    }
}

@Suite struct ActionTests {
    @MainActor @Test func performRevealsExistingPathsAndCopies() {
        let fake = FakeActions(existing: ["/here"])
        #expect(RowAction.reveal("Reveal", path: "/here").perform(with: fake))
        #expect(!RowAction.reveal("Reveal", path: "/gone").perform(with: fake))
        #expect(RowAction.copy("Copy", text: "abc").perform(with: fake))
        #expect(fake.revealed == ["/here"])
        #expect(fake.copied == ["abc"])
    }

    @MainActor @Test func systemRevealReturnsFalseForMissingPath() {
        #expect(!SystemActions().reveal("/nonexistent/\(UUID().uuidString)"))
    }
}

@Suite struct StoreRouteTests {
    @MainActor @Test func openingTheSameRouteTwiceGivesTwoIDs() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-route-\(UUID().uuidString)")
        let store = Store(claudeDir: dir, projectsDir: dir, cacheURL: dir.appendingPathComponent("c.plist"))
        let r = Route(.tasks, selectedId: "s/b1")
        store.open(r)
        let first = store.routeID
        store.open(r)
        #expect(store.route == r)
        #expect(store.routeID != first)
    }

    /// A route is applied once: a later plain "Open window" must not re-apply it.
    @MainActor @Test func aRouteIsTakenOnce() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-route-\(UUID().uuidString)")
        let store = Store(claudeDir: dir, projectsDir: dir, cacheURL: dir.appendingPathComponent("c.plist"))
        let r = Route(.worktrees, chip: "safe")
        store.open(r)
        #expect(store.takeRoute() == r)
        #expect(store.takeRoute() == nil)
        #expect(store.route == nil)
    }
}

/// A route keeps only a row and a chip that exist in its section, so nothing stays armed.
@Suite struct RouteResolveTests {
    let r = SampleReports.attention(now: 10_000)

    @Test func existingRowAndChipAreKept() {
        let route = Route(.health, selectedId: "s-mobile").resolved(in: r, now: 10_000)
        #expect(route == Route(.health, selectedId: "s-mobile"))
        #expect(Route(.worktrees, chip: "safe").resolved(in: r, now: 10_000) == Route(.worktrees, chip: "safe"))
    }

    @Test func missingRowAndChipAreDropped() {
        #expect(Route(.tasks, selectedId: "nope").resolved(in: r, now: 10_000) == Route(.tasks))
        #expect(Route(.folders, chip: "nope").resolved(in: r, now: 10_000) == Route(.folders))
    }

    @Test func aRowOutsideTheRoutesChipIsDropped() {
        let blocked = "/Users/me/Projects/shop/.claude/worktrees/numbers"
        let safe = "/Users/me/Projects/admin/.claude/worktrees/gentle-hopper"
        #expect(Route(.worktrees, selectedId: blocked, chip: "safe").resolved(in: r, now: 10_000)
                == Route(.worktrees, chip: "safe"))
        #expect(Route(.worktrees, selectedId: safe, chip: "safe").resolved(in: r, now: 10_000)
                == Route(.worktrees, selectedId: safe, chip: "safe"))
    }

    @Test func aPresentDynamicChipAndAllAreKept() {
        #expect(Route(.health, chip: "compaction_churn").resolved(in: r, now: 10_000) == Route(.health, chip: "compaction_churn"))
        #expect(Route(.sessions, chip: "all").resolved(in: r, now: 10_000) == Route(.sessions, chip: "all"))
    }

    @Test func leftoversNotScannedYetKeepsTheRoute() {
        var noLeftovers = r
        noLeftovers.leftovers = nil
        let route = Route(.folders, selectedId: "x", chip: "undetermined")
        #expect(route.resolved(in: noLeftovers, now: 10_000) == route)
        #expect(Route(.worktrees, selectedId: "x").resolved(in: noLeftovers, now: 10_000) == Route(.worktrees, selectedId: "x"))
    }

    @Test func noReportYetKeepsTheRoute() {
        let route = Route(.sessions, selectedId: "101", chip: "x")
        #expect(route.resolved(in: nil, now: 10_000) == route)
    }
}
