import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct ProjectRowsTests {
    let now = 1_796_400_000.0

    @Test func projectsSectionComesFirst() {
        #expect(SidebarSection.allCases.first == .projects)
        #expect(SidebarSection.projects.group == "Projects")
    }

    @Test func listOrdersNeedsYouFirstThenRemovable() {
        let r = SampleReports.attention(now: now)
        let rows = ProjectRows.list(SampleProjects.inventory(now: now), report: r)
        #expect(rows.first?.tone == .attention) // the project with the waiting session
        #expect(rows.last?.id == ProjectRows.goneId) // gone projects collapse into one row at the end
    }

    @Test func pageGroupsAreInSpecOrder() {
        let inv = SampleProjects.inventory(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let groups = ProjectRows.page(id, inv, report: SampleReports.attention(now: now), now: now).map(\.group)
        var seen: [ProjectGroup] = []
        for g in groups where seen.last != g { seen.append(g) }
        #expect(seen == ProjectGroup.allCases.filter(seen.contains))
    }

    @Test func toneFollowsStatus() {
        let inv = SampleProjects.inventory(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let rows = ProjectRows.page(id, inv, report: SampleReports.attention(now: now), now: now)
        let wts = rows.filter { $0.group == .worktrees }
        #expect(wts.contains { $0.tone == .done && $0.systemImage == "arrow.triangle.merge" })   // safe
        #expect(wts.contains { $0.tone == .open && $0.systemImage == "arrow.triangle.branch" })  // live session
        #expect(rows.filter { $0.group == .branches }.contains { $0.tags.contains { $0.text == "default" } })
    }

    @Test func unknownLiveListMakesSessionRowsIdle() {
        var r = SampleReports.attention(now: now)
        r.stats.sessionsDirError = "EACCES"
        let inv = SampleProjects.inventory(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let tr = ProjectRows.page(id, inv, report: r, now: now).filter { $0.group == .transcripts }
        #expect(tr.allSatisfy { $0.tone != .done })
    }

    @Test func rowIdsAreUniqueAcrossTheSection() {
        let inv = SampleProjects.inventory(now: now)
        let r = SampleReports.attention(now: now)
        let ids = ProjectRows.list(inv, report: r).map(\.id).flatMap { ProjectRows.page($0, inv, report: r, now: now) }
            .flatMap { [$0] + $0.children }.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func worktreeRowsFollowTheCurrentReport() {
        let inv = SampleProjects.inventory(now: now)
        let shop = inv.projects.first { $0.name == "shop" }!
        let safe = shop.worktrees.first { $0.safeToRemove }!
        var r = SampleReports.attention(now: now)
        let i = r.leftovers!.worktrees.firstIndex { $0.path == safe.path }!
        r.leftovers!.worktrees[i].blockers = ["in_use_by_session"] // what a fast scan relabel sets
        let row = ProjectRows.page(shop.id, inv, report: r, now: now).first { $0.id == "\(shop.id)|worktree:\(safe.path)" }!
        #expect(row.tone == .open)
    }

    @Test func orphanLeftoversAreGrayNoSession() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].leftovers.append(SessionLeftover(kind: .sessionEnv, sessionId: "nobody", path: "/x/nobody", bytes: 0, lastModified: nil))
        let rows = ProjectRows.page(inv.projects[i].id, inv, report: nil, now: now).flatMap(\.children)
        let orphan = rows.first { $0.id.hasSuffix("leftover:sessionEnv:/x/nobody") }!
        #expect(orphan.tone == .idle && orphan.tags.map(\.text) == ["no session"])
    }

    @Test func liveSessionGoesByItsCwd() {
        let inv = SampleProjects.inventory(now: now)
        var s = SampleReports.attention(now: now).live[0]
        s.cwd = "/Users/me/Projects/atlas/sub"
        #expect(ProjectRows.projectId(ofLive: s, inv, resolve: { $0 }) == "repo:/Users/me/Projects/atlas")
        s.cwd = "/somewhere/else"
        #expect(ProjectRows.projectId(ofLive: s, inv, resolve: { $0 }) == "norepo")
        var r = SampleReports.attention(now: now)
        r.live = [s]
        #expect(ProjectRows.list(inv, report: r).contains { $0.id == "norepo" }) // shown although otherwise empty
    }

    @Test func manyEndedTranscriptsFold() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].sessions = (0..<30).map {
            ProjectSession(id: "x\($0)", title: nil, cwd: nil, paths: ["/p/x\($0).jsonl"], bytes: 10, subagentCount: 0,
                           lastActivity: now - Double($0), inWindow: true, worktree: nil, flags: [])
        }
        let tr = ProjectRows.page(inv.projects[i].id, inv, report: nil, now: now).filter { $0.group == .transcripts }
        #expect(tr.count == 21)
        #expect(tr.last?.title == "+ 10 more ended")
    }

    @Test func unmergedTagNamesTheDefaultBranchOrSaysNotMerged() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        func tag() -> String? {
            ProjectRows.page(inv.projects[i].id, inv, report: nil, now: now)
                .first { $0.title == "vat-rates" }?.tags.first?.text
        }
        inv.projects[i].defaultName = "master"
        #expect(tag() == "4 not in master")
        inv.projects[i].defaultName = nil
        #expect(tag() == "4 not merged")
    }

    @Test func resolveParameterIsUsedAndDefaultsToIdentity() {
        let inv = SampleProjects.inventory(now: now)
        var s = SampleReports.attention(now: now).live[0]
        s.cwd = "/alias/atlas/sub"
        var r = SampleReports.attention(now: now)
        r.live = [s]
        let atlas = "repo:/Users/me/Projects/atlas"
        let viaAlias: (String) -> String = { $0.replacingOccurrences(of: "/alias", with: "/Users/me/Projects") }
        #expect(ProjectRows.page(atlas, inv, report: r, now: now).filter { $0.group == .live }.isEmpty)
        let live = ProjectRows.page(atlas, inv, report: r, now: now, resolve: viaAlias).filter { $0.group == .live }
        #expect(live.count == 1)
        #expect(ProjectRows.find(live[0].id, inv, report: r, now: now, resolve: viaAlias)?.id == live[0].id)
        #expect(ProjectRows.find(live[0].id, inv, report: r, now: now) == nil)
        #expect(ProjectRows.list(inv, report: r, resolve: viaAlias).contains { $0.id == atlas })
        #expect(ProjectRows.header(atlas, inv, report: r, resolve: viaAlias) != nil)
    }

    @Test func waitingLiveSessionCountsByItsCwdEvenWithoutATranscriptRow() {
        let inv = SampleProjects.inventory(now: now)
        var r = SampleReports.attention(now: now)
        var s = r.live[0]
        s.sessionId = "ghost"; s.cwd = "/Users/me/Projects/atlas/sub"; s.status = "waiting"
        r.live = [s]
        r.backgroundTasks = []
        r.needsYou = [NeedsYouItem(pid: s.pid, sessionId: "ghost", name: nil, cwd: s.cwd, reason: "x", status: "waiting", waitSeconds: 5)]
        let rows = ProjectRows.list(inv, report: r)
        #expect(rows.first?.id == "repo:/Users/me/Projects/atlas")
        #expect(rows.first?.tone == .attention)
        #expect(rows.first?.subtitle.hasPrefix("1 waiting") == true)
    }

    @Test func goneRowsAreFoundAndShowEverythingOfGoneProjects() {
        var inv = SampleProjects.inventory(now: now)
        let g = inv.projects.firstIndex { $0.kind == .gone }!
        inv.projects[g].leftovers.append(SessionLeftover(kind: .fileHistory, sessionId: "s-proto", path: "/x/fh/s-proto", bytes: 5, lastModified: nil))
        inv.projects[g].sessions.append(ProjectSession(id: "s-extra", title: nil, cwd: inv.projects[g].path, paths: ["/p/s-extra.jsonl"], bytes: 1,
                                                        subagentCount: 0, lastActivity: now, inWindow: true, worktree: nil, flags: []))
        var r = SampleReports.attention(now: now)
        var s = r.live[0]
        s.cwd = (inv.projects[g].path ?? "") + "/sub"
        r.live = [s]
        let rows = ProjectRows.page(ProjectRows.goneId, inv, report: r, now: now)
        #expect(rows.contains { $0.group == .gone })
        #expect(rows.contains { $0.group == .live })
        #expect(rows.contains { $0.group == .leftovers })
        #expect(rows.filter { $0.group == .transcripts }.map(\.title).sorted() == ["s-extra", "s-proto"]) // its folder holds memory: s-proto is a row of its own
        let folder = rows.first { $0.group == .gone }!
        #expect(ProjectRows.find(folder.id, inv, report: r, now: now)?.id == folder.id)
        #expect(ProjectRows.find(rows.first { $0.group == .live }!.id, inv, report: r, now: now)?.group == .live)
    }

    @Test func effectiveIdFallsBackToTheFirstRowWhenTheStoredProjectIsGone() {
        let list = ProjectRows.list(SampleProjects.inventory(now: now), report: nil)
        #expect(ProjectRows.effectiveId("repo:/Users/me/Projects/shop", in: list) == "repo:/Users/me/Projects/shop")
        #expect(ProjectRows.effectiveId(ProjectRows.goneId, in: list) == ProjectRows.goneId)
        #expect(ProjectRows.effectiveId("repo:/vanished", in: list) == list.first?.id)
        #expect(ProjectRows.effectiveId(nil, in: list) == list.first?.id)
        #expect(ProjectRows.effectiveId("", in: list) == list.first?.id)
        #expect(ProjectRows.effectiveId("x", in: []) == nil)
    }

    @Test func currentKeepsTheWorktreeOrderRule() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].worktrees = Leftovers.ordered(inv.projects[i].worktrees)
        let shop = inv.projects[i]
        let first = shop.worktrees[0]
        #expect(first.safeToRemove)
        var r = SampleReports.attention(now: now)
        let k = r.leftovers!.worktrees.firstIndex { $0.path == first.path }!
        r.leftovers!.worktrees[k].blockers = ["in_use_by_session"]
        let swapped = shop.worktrees.map { w in r.leftovers!.worktrees.first { $0.path == w.path } ?? w }
        #expect(swapped.map(\.path) != Leftovers.ordered(swapped).map(\.path)) // the swap alone would leave it out of order
        #expect(ProjectRows.current(shop, report: r).worktrees.map(\.path) == Leftovers.ordered(swapped).map(\.path))
    }

    @Test func leftoverChildIdsAreUniquePerPath() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].leftovers = ["/tmp/a/S/tasks", "/tmp/b/S/tasks"].map {
            SessionLeftover(kind: .taskOutput, sessionId: "S", path: $0, bytes: 1, lastModified: nil)
        }
        let kids = ProjectRows.page(inv.projects[i].id, inv, report: nil, now: now).flatMap(\.children).filter { $0.id.contains("leftover:taskOutput") }
        #expect(kids.count == 2 && Set(kids.map(\.id)).count == 2)
    }

    @Test func everyWorktreeBlockerHasATag() {
        func row(_ blockers: [String], ahead: Int?) -> ProjectItemRow {
            let w = WorktreeReport(path: "/r/.claude/worktrees/a", repo: "/r", branch: nil, headOnBranch: true, dirtyCount: 0, upstream: "o/b",
                                   ahead: ahead, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: 10, ageDays: 1,
                                   liveSession: false, blockers: blockers)
            return ProjectRows.worktreeRow(w, project: "p")
        }
        #expect(row(["not_a_worktree"], ahead: nil).tags.contains(Tag(text: "not a worktree", tone: .attention)))
        #expect(row(["unpushed_commits"], ahead: nil).tags.contains(Tag(text: "unpushed", tone: .attention)))
        #expect(row(["unpushed_commits"], ahead: 0).tags.contains(Tag(text: "unpushed", tone: .attention)))
        #expect(row(["unpushed_commits"], ahead: 3).tags.map(\.text) == ["3 unpushed"]) // the count wins, no duplicate
    }

    /// Same rules as the MCP server (AgentViews.worktreeBlockers): a merged branch is not "unpushed",
    /// commits missing from the default branch show, and an unknown merge state says so.
    @Test func worktreeTagsFollowMergeState() {
        func br(_ name: String, merged: Bool, notIn: Int?, isDefault: Bool = false) -> BranchInfo {
            BranchInfo(name: name, tip: "abc", upstream: nil, upstreamExists: false, merged: merged, noOwnCommits: false,
                       notInDefault: notIn, checkedOutAt: "/r/.claude/worktrees/a", isDefaultLocal: isDefault, lastCommitAt: nil)
        }
        func row(_ branch: String, _ blockers: [String], ahead: Int?, _ branches: [BranchInfo]?) -> ProjectItemRow {
            let w = WorktreeReport(path: "/r/.claude/worktrees/a", repo: "/r", branch: branch, headOnBranch: true, dirtyCount: 0,
                                   upstream: "o/b", ahead: ahead, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: 10, ageDays: 1,
                                   liveSession: false, blockers: blockers)
            return ProjectRows.worktreeRow(w, project: "p", branches: branches, defaultName: "main")
        }
        let merged = row("f", ["unpushed_commits", "submodules_not_checked"], ahead: 2, [br("f", merged: true, notIn: nil)])
        #expect(!merged.tags.map(\.text).contains { $0.contains("unpushed") })
        #expect(merged.systemImage != "arrow.up.circle")
        let onMain = row("main", ["unpushed_commits"], ahead: 2, [br("main", merged: true, notIn: nil, isDefault: true)])
        #expect(onMain.tags.map(\.text).contains("2 unpushed")) // the default branch is trivially merged
        let ahead = row("f", ["uncommitted_changes"], ahead: 0, [br("f", merged: false, notIn: 1)])
        #expect(ahead.tags.contains(Tag(text: "1 not in main", tone: .attention)))
        let gone = row("f", [], ahead: 0, [br("other", merged: false, notIn: 1)])
        #expect(gone.tags.contains(Tag(text: "merge unknown", tone: .attention)))
        let onlyUnpushed = row("f", ["unpushed_commits"], ahead: 2, [br("f", merged: true, notIn: nil)])
        #expect(onlyUnpushed.tags.map(\.text) == ["merged"]) // says why it is not "unpushed"
        let unchecked = row("f", ["unpushed_commits"], ahead: 2, []) // branch scan failed or empty: raw blockers + unknown
        #expect(unchecked.tags.map(\.text) == ["2 unpushed", "merge unknown"])
    }

    @Test func folderRowUsesItsNewestSession() {
        func s(_ id: String, _ cwd: String, _ at: Double) -> FolderSession {
            FolderSession(id: id, path: "/p/\(id).jsonl", cwd: cwd, cwdState: .gone, bytes: 1, lastModified: at)
        }
        let f = FolderInventory(name: "-x", path: "/p", sessions: [s("a", "/old/oldname", 1), s("b", "/old/newname", 9)],
                                hasMemory: false, sizeBytes: 2)
        let row = ProjectRows.folderRow(f, project: "p", report: nil, now: now)
        #expect(row.title == "newname")
        #expect(row.facts.contains { $0.value == "/old/newname" })
    }
}
