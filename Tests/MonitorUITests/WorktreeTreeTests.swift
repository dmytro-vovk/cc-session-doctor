import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct WorktreeTreeTests {
    func wt(_ repo: String, _ name: String, size: Int64? = 100, age: Int = 1, blockers: [String] = []) -> WorktreeRow {
        WorktreeRow(id: "/tmp/p/\(repo)/.claude/worktrees/\(name)", title: "\(repo) › \(name)", repo: "/tmp/p/\(repo)",
                    branch: "claude/\(name)", blockers: blockers, dirty: 0, ahead: 0, secretLike: [], liveSession: false,
                    size: size, ageDays: age)
    }

    @Test func namesComeFromThePath() {
        let r = wt("mail", "brave-7c")
        #expect(r.projectName == "mail")
        #expect(r.name == "brave-7c")
        var other = r; other.id = "/tmp/elsewhere/feature-x"
        #expect(other.name == "feature-x")
    }

    @Test func projectNameIsSearchable() {
        var r = wt("mail", "a"); r.title = "/tmp/elsewhere/a" // a worktree outside .claude/worktrees
        #expect(r.matches("mail"))
    }

    @Test func groupsByRepoWithAggregatesOverShownRows() {
        let rows = [wt("mail", "a", size: 300, age: 9), wt("mail", "b", size: nil, age: 2, blockers: ["dirty"]),
                    wt("dns", "c", size: 50, age: 5)]
        let g = WorktreeTree.groups(rows, all: rows, order: WorktreeNode.defaultOrder)
        #expect(g.map(\.name) == ["mail", "dns"]) // total size, largest first
        let mail = g[0]
        #expect(mail.id == "project:/tmp/p/mail")
        #expect(mail.count == 2 && mail.safeCount == 1 && mail.blockedCount == 1)
        #expect(mail.size == 300) // unknown sizes are left out of the total
        #expect(mail.newestAgeDays == 2)
        #expect(mail.statusText == "1 of 2 safe")
        #expect(!mail.allSafe && mail.anyBlocked)
        #expect(g[1].allSafe && !g[1].anyBlocked)
    }

    @Test func unknownTotalWhenNoSizeIsKnown() {
        let rows = [wt("mail", "a", size: nil)]
        let g = WorktreeTree.groups(rows, all: rows, order: WorktreeNode.defaultOrder)
        #expect(g[0].size == nil && g[0].sizeText == "?")
    }

    @Test func anyBlockedLooksAtAllRowsNotJustShown() {
        let safe = wt("mail", "a"), blocked = wt("mail", "b", blockers: ["dirty"])
        let g = WorktreeTree.groups([safe], all: [safe, blocked], order: WorktreeNode.defaultOrder)
        #expect(g[0].count == 1 && g[0].anyBlocked)
    }

    @Test func childrenAndProjectsSortByTheSameColumn() {
        let rows = [wt("b-proj", "z", size: 10, age: 3), wt("b-proj", "y", size: 30, age: 1),
                    wt("a-proj", "x", size: 25, age: 7)]
        let bySizeDown = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.size, order: .reverse)])
        #expect(bySizeDown.map(\.name) == ["b-proj", "a-proj"]) // 40 vs 25
        #expect(bySizeDown[0].children.map(\.name) == ["y", "z"])
        let byName = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.worktree)])
        #expect(byName.map(\.name) == ["a-proj", "b-proj"])
        #expect(byName[1].children.map(\.name) == ["y", "z"])
        let byNewest = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.modified)])
        #expect(byNewest.map(\.name) == ["b-proj", "a-proj"]) // newest 1d vs 7d
        #expect(byNewest[0].children.map(\.name) == ["y", "z"])
    }

    @Test func statusSortsProjectsByBlockedCount() {
        let rows = [wt("calm", "a"), wt("busy", "b", blockers: ["dirty"]), wt("busy", "c", blockers: ["dirty"]),
                    wt("some", "d", blockers: ["dirty"]), wt("some", "e")]
        let g = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.status, order: .reverse)])
        #expect(g.map(\.name) == ["busy", "some", "calm"])
        #expect(g[1].children.map(\.name) == ["d", "e"]) // blocked first when reversed
    }

    @Test func tiesFallBackToName() {
        let rows = [wt("b", "q", size: 5), wt("a", "p", size: 5)]
        let g = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.size)])
        #expect(g.map(\.name) == ["a", "b"])
    }

    @Test func noShownRowsNoProject() {
        let all = [wt("mail", "a"), wt("dns", "b", blockers: ["dirty"])]
        let safeOnly = all.filter { $0.shown(in: "safe") }
        #expect(WorktreeTree.groups(safeOnly, all: all, order: WorktreeNode.defaultOrder).map(\.name) == ["mail"])
    }

    @Test func visibleIdsSkipCollapsedChildren() {
        let rows = [wt("mail", "a"), wt("dns", "b")]
        let g = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.worktree)])
        let ids = WorktreeTree.visibleIds(g) { $0.name == "mail" }
        #expect(ids == ["project:/tmp/p/dns", "project:/tmp/p/mail", rows[0].id])
    }

    @Test func groupLookupById() {
        let rows = [wt("mail", "a", size: 10), wt("mail", "b", size: 20, blockers: ["dirty"]), wt("dns", "c")]
        let g = WorktreeTree.group("project:/tmp/p/mail", in: rows)
        #expect(g?.count == 2 && g?.size == 30 && g?.anyBlocked == true)
        #expect(WorktreeTree.group(rows[0].id, in: rows) == nil)
        #expect(WorktreeTree.group("project:/tmp/p/gone", in: rows) == nil)
        #expect(g?.facts.first == Fact(label: "Repo", value: "/tmp/p/mail"))
    }

    @Test func nodeSortValues() {
        let r = wt("mail", "Abc", size: 7, age: 4)
        #expect(WorktreeNode.worktree(r).sortValue(.worktree) == .text("abc"))
        #expect(WorktreeNode.worktree(r).sortValue(.size) == .number(7))
        #expect(WorktreeNode.worktree(r).id == r.id)
    }
}
