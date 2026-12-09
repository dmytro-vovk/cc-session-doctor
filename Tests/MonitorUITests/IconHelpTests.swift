import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Every icon on the Projects page says what it means: the shape and colour alone were not clear.
@MainActor @Suite struct IconHelpTests {
    let now = 1_796_400_000.0

    func allRows(_ inv: ProjectInventory, _ r: Report) -> [ProjectItemRow] {
        let ids = ProjectRows.list(inv, report: r).map(\.id)
        return ids.flatMap { ProjectRows.page($0, inv, report: r, now: now) }.flatMap { [$0] + $0.children }
    }

    @Test(arguments: [false, true]) func everyIconHasHelp(quiet: Bool) {
        let inv = SampleProjects.inventory(now: now)
        let r = quiet ? SampleReports.clear(now: now) : SampleReports.attention(now: now)
        let list = ProjectRows.list(inv, report: r)
        #expect(!list.isEmpty)
        for row in list { #expect(!row.iconHelp.isEmpty, "list row \(row.id) (\(row.systemImage))") }
        let rows = allRows(inv, r)
        #expect(rows.count > 10)
        for row in rows { #expect(!row.iconHelp.isEmpty, "row \(row.id) (\(row.systemImage))") }
    }

    @Test func helpMatchesWhatTheIconShows() {
        let inv = SampleProjects.inventory(now: now)
        let r = SampleReports.attention(now: now)
        let rows = allRows(inv, r)
        // Each icon has one meaning: rows with the same icon in the same group never disagree on what it means
        // in a way that contradicts the icon (e.g. a merge icon described as not merged).
        for row in rows where row.systemImage == "arrow.triangle.merge" {
            #expect(row.iconHelp.localizedCaseInsensitiveContains("merged") || row.iconHelp.localizedCaseInsensitiveContains("safe"),
                    "\(row.id): \(row.iconHelp)")
            #expect(!row.iconHelp.localizedCaseInsensitiveContains("not merged"), "\(row.id): \(row.iconHelp)")
        }
        for row in rows where row.systemImage == "doc.badge.ellipsis" {
            #expect(row.iconHelp.localizedCaseInsensitiveContains("uncommitted"), "\(row.id): \(row.iconHelp)")
        }
        for row in rows where row.systemImage == "exclamationmark.bubble" {
            #expect(row.iconHelp.localizedCaseInsensitiveContains("waiting"), "\(row.id): \(row.iconHelp)")
        }
    }

    func wt(_ blockers: [String]) -> WorktreeReport {
        WorktreeReport(path: "/r/.claude/worktrees/w", repo: "/r", branch: "w", headOnBranch: true, dirtyCount: 0, upstream: nil,
                       ahead: nil, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: 1, ageDays: 1, liveSession: false,
                       blockers: blockers)
    }

    /// "Safe" means clean, nothing unpushed and not in use: merging is not checked, so the text must not say it.
    @Test func safeWorktreeDoesNotClaimMerged() {
        let h = ProjectRows.worktreeRow(wt([]), project: "p").iconHelp
        #expect(!h.localizedCaseInsensitiveContains("merged"), "\(h)")
        #expect(h.localizedCaseInsensitiveContains("safe"), "\(h)")
    }

    /// Recent activity in the worktree is not a session.
    @Test func recentlyActiveWorktreeIsNotCalledInUseBySession() {
        let recent = ProjectRows.worktreeRow(wt(["recently_active"]), project: "p").iconHelp
        #expect(!recent.localizedCaseInsensitiveContains("session"), "\(recent)")
        #expect(recent.localizedCaseInsensitiveContains("recently"), "\(recent)")
        let live = ProjectRows.worktreeRow(wt(["live_session"]), project: "p").iconHelp
        #expect(live.localizedCaseInsensitiveContains("session"), "\(live)")
    }

    /// When live sessions could not be read every transcript counts as in use; that is not a live subagent.
    @Test func unknownLiveSessionsAreNotCalledASubagent() {
        let s = ProjectSession(id: "s1", title: "t", cwd: "/r", paths: ["/t/s1.jsonl"], bytes: 1, subagentCount: 0,
                               lastActivity: now - 60, inWindow: true, worktree: nil, flags: [])
        let p = Project(id: "repo:/r", kind: .repo, name: "r", path: "/r", sessions: [s])
        let unknown = ProjectRows.transcriptRows(p, live: LiveState(sessionIds: [], unknown: true), now: now)[0].iconHelp
        #expect(!unknown.localizedCaseInsensitiveContains("subagent"), "\(unknown)")
        #expect(unknown.localizedCaseInsensitiveContains("could not"), "\(unknown)")
        let ended = ProjectRows.transcriptRows(p, live: LiveState(sessionIds: [], unknown: false), now: now)[0].iconHelp
        #expect(ended == "Transcript of an ended session")
    }

    /// The No repo page lists transcript folders whose folder still exists or is undetermined: not "gone".
    @Test func noRepoFoldersAreNotCalledGone() throws {
        let f = FolderInventory(name: "f", path: "/c/projects/f",
                                sessions: [FolderSession(id: "S1", path: "/c/projects/f/S1.jsonl", cwd: "/tmp/x",
                                                         cwdState: .undetermined, bytes: 10, lastModified: 1)],
                                hasMemory: false, sizeBytes: 15)
        let p = Project(id: ProjectKey.noRepo.id, kind: .noRepo, name: "No repo", path: nil, folders: [f])
        let inv = ProjectInventory(projects: [p], generatedAt: now)
        let rows = ProjectRows.page(p.id, inv, report: SampleReports.clear(now: now), now: now).filter { $0.group == .unknownFolders }
        try #require(!rows.isEmpty)
        for row in rows {
            #expect(!row.iconHelp.localizedCaseInsensitiveContains("gone"), "\(row.iconHelp)")
            // Its folder could not be checked: whether it is in a repository is unknown.
            #expect(!row.iconHelp.localizedCaseInsensitiveContains("outside"), "\(row.iconHelp)")
        }
        let listHelp = ProjectRows.list(inv, report: SampleReports.clear(now: now)).first { $0.id == p.id }?.iconHelp ?? ""
        #expect(!listHelp.isEmpty && !listHelp.localizedCaseInsensitiveContains("outside"), "\(listHelp)")
    }

    /// A branch is deleted, not moved to the Trash.
    @Test func branchCheckboxSaysDelete() {
        let branch = RemovalItem.branch(repo: "/r", name: "b", tip: "abc", afterWorktree: nil)
        #expect(ProjectsView.tickHelp(branch).localizedCaseInsensitiveContains("delete"))
        #expect(!ProjectsView.tickHelp(branch).localizedCaseInsensitiveContains("trash"))
        #expect(ProjectsView.tickHelp(.worktree(path: "/r/w", repo: "/r")).localizedCaseInsensitiveContains("trash"))
    }

    @Test func chevronHelpCountsRows() {
        #expect(ProjectsView.expandHelp(expanded: false, count: 1) == "Show the 1 row inside")
        #expect(ProjectsView.expandHelp(expanded: true, count: 3) == "Hide the 3 rows inside")
    }
}
