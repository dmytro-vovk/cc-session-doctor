import Testing
@testable import MonitorUI

@MainActor @Suite struct WorktreeExpansionTests {
    func g(_ repo: String, blocked: Bool) -> WorktreeGroup { WorktreeGroup(repo: repo, children: [], anyBlocked: blocked) }

    @Test func untouchedProjectsOpenWhenSomethingIsBlocked() {
        let e = WorktreeExpansion()
        #expect(e.isExpanded(g("/r/a", blocked: true), filtering: false))
        #expect(!e.isExpanded(g("/r/b", blocked: false), filtering: false))
    }

    @Test func toggleOverridesTheDefault() {
        let e = WorktreeExpansion()
        e.set(g("/r/a", blocked: true), expanded: false, filtering: false)
        e.set(g("/r/b", blocked: false), expanded: true, filtering: false)
        #expect(!e.isExpanded(g("/r/a", blocked: true), filtering: false))
        #expect(e.isExpanded(g("/r/b", blocked: false), filtering: false))
    }

    @Test func filteringOpensAllAndItsTogglesAreDroppedAfter() {
        let e = WorktreeExpansion()
        let a = g("/r/a", blocked: false), b = g("/r/b", blocked: false)
        #expect(e.isExpanded(a, filtering: true))
        e.set(b, expanded: false, filtering: true)
        #expect(!e.isExpanded(b, filtering: true))
        #expect(!e.isExpanded(b, filtering: false)) // the saved state, untouched
        e.filterCleared()
        #expect(e.isExpanded(b, filtering: true))
    }

    @Test func revealOpensTheProject() {
        let e = WorktreeExpansion()
        let a = g("/r/a", blocked: false)
        e.set(a, expanded: false, filtering: true)
        e.reveal(repo: "/r/a")
        #expect(e.isExpanded(a, filtering: false) && e.isExpanded(a, filtering: true))
    }

    @Test func whitespaceIsNotAFilter() {
        #expect(!WorktreeExpansion.isFiltering("  "))
        #expect(WorktreeExpansion.isFiltering(" mail"))
    }
}
