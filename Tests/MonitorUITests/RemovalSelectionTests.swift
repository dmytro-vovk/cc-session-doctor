import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RemovalSelectionTests {
    let now = 1_796_400_000.0
    let shop = "repo:/Users/me/Projects/shop"

    func wt(_ path: String, repo: String, safe: Bool) -> WorktreeReport {
        WorktreeReport(path: path, repo: repo, branch: nil, headOnBranch: true, dirtyCount: safe ? 0 : 1, upstream: nil, ahead: nil,
                       ignoredCount: 0, secretLikeIgnored: [], sizeBytes: 100, ageDays: 1, liveSession: false,
                       blockers: safe ? [] : ["uncommitted_changes"])
    }

    func br(_ n: String, out: String? = nil, upstream: Bool = false, noOwn: Bool = false) -> BranchInfo {
        BranchInfo(name: n, tip: "abc\(n)", upstream: upstream ? "refs/remotes/origin/\(n)" : nil, upstreamExists: upstream,
                   merged: true, noOwnCommits: noOwn, notInDefault: nil, checkedOutAt: out, isDefaultLocal: false, lastCommitAt: nil)
    }

    /// Repo /r: safe worktree a (branch wa), blocked worktree b (branch wb), merged branches m and t (tracks),
    /// a gone-worktree folder f holding session S1 (also a transcript row), session S2.
    func custom() -> ProjectInventory {
        let a = "/r/.claude/worktrees/a", b = "/r/.claude/worktrees/b"
        let s1 = ProjectSession(id: "S1", title: nil, cwd: a, paths: ["/c/projects/f/S1.jsonl"], bytes: 10, subagentCount: nil,
                                lastActivity: 1, inWindow: true, worktree: nil, flags: [])
        var s2 = s1; s2.id = "S2"; s2.paths = ["/c/projects/g/S2.jsonl"]; s2.bytes = 7
        let f = FolderInventory(name: "f", path: "/c/projects/f",
                                sessions: [FolderSession(id: "S1", path: "/c/projects/f/S1.jsonl", cwd: "/r/.claude/worktrees/gone",
                                                         cwdState: .gone, bytes: 10, lastModified: 1)],
                                hasMemory: false, sizeBytes: 15)
        let p = Project(id: "repo:/r", kind: .repo, name: "r", path: "/r", sessions: [s1, s2],
                        worktrees: [wt(a, repo: "/r", safe: true), wt(b, repo: "/r", safe: false)],
                        branches: [br("wa", out: a), br("wb", out: b), br("m"), br("t", upstream: true), br("n", noOwn: true)],
                        folders: [f], defaultName: "main")
        return ProjectInventory(projects: [p], generatedAt: now)
    }

    @Test func sampleShopOffersOnlyWhatIsSafeAndNotInUse() {
        let inv = SampleProjects.inventory(now: now), r = SampleReports.attention(now: now)
        let rem = RemovalSelection.removables(shop, inv, report: r)
        let p = ProjectRows.current(inv.projects.first { $0.id == shop }!, report: r)
        for w in p.worktrees { #expect((rem["\(shop)|worktree:\(w.path)"] != nil) == w.safeToRemove) }
        #expect(rem["\(shop)|branch:old-export"]?.safe == true)
        #expect(rem["\(shop)|branch:develop"]?.safe == false) // tracks an existing upstream
        for b in ["main", "fresh", "vat-rates"] { #expect(rem["\(shop)|branch:\(b)"] == nil) }
        let live = Set(r.live.map(\.sessionId))
        for s in p.sessions { #expect((rem["\(shop)|session:\(s.id)"] != nil) == !live.contains(s.id)) }
        #expect(rem.keys.filter { $0.contains("|leftover:") }.count == 3)
        #expect(rem["\(shop)|folder:/Users/me/.claude/projects/-Users-me-Projects-shop--claude-worktrees-tax-fix"] != nil)
    }

    @Test func goneMemoryFolderIsNeverOffered() {
        let inv = SampleProjects.inventory(now: now)
        #expect(RemovalSelection.removables(ProjectRows.goneId, inv, report: SampleReports.attention(now: now))
            .keys.allSatisfy { !$0.contains("|folder:") })
    }

    @Test func unknownLiveListOffersNothingTiedToASession() {
        var r = SampleReports.attention(now: now)
        r.stats.sessionsDirError = "unreadable"
        let rem = RemovalSelection.removables(shop, SampleProjects.inventory(now: now), report: r)
        #expect(rem.keys.allSatisfy { !$0.contains("|session:") && !$0.contains("|leftover:") && !$0.contains("|folder:") })
        #expect(rem["\(shop)|branch:old-export"] != nil)
    }

    @Test func worktreesOwnBranchComesWithItsWorktreeOnly() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        let wa = "repo:/r|branch:wa", a = "repo:/r|worktree:/r/.claude/worktrees/a"
        #expect(rem["repo:/r|branch:wb"] == nil) // its worktree is blocked
        #expect(rem[wa]?.requires == [a])
        #expect(rem[wa]?.item == .branch(repo: "/r", name: "wa", tip: "abcwa", afterWorktree: "/r/.claude/worktrees/a"))
        let ticked = RemovalSelection.toggle(wa, in: [], rem)
        #expect(ticked == [wa, a])
        #expect(RemovalSelection.toggle(a, in: ticked, rem).isEmpty) // unticking the worktree unticks its branch
        #expect(RemovalSelection.toggle(wa, in: ticked, rem) == [a]) // the worktree may go alone
    }

    @Test func folderTicksItsTranscriptsAndCountsFilesOnce() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        let f = "repo:/r|folder:/c/projects/f", s1 = "repo:/r|session:S1"
        let sel = RemovalSelection.toggle(f, in: [], rem)
        #expect(sel == [f, s1])
        #expect(RemovalSelection.bytes(sel, rem) == 15)
        #expect(RemovalSelection.count(sel, rem) == 1)
        #expect(RemovalSelection.toggle(s1, in: sel, rem).isEmpty) // unticking a transcript unticks its folder
        #expect(RemovalSelection.items(sel, rem) == [.goneFolder(path: "/c/projects/f"), .transcript(sessionId: "S1", paths: ["/c/projects/f/S1.jsonl"])])
    }

    @Test func sessionWithOneFileInATickedFolderIsCountedOnce() {
        var inv = custom()
        inv.projects[0].sessions[0].paths.append("/c/projects/h/S1.jsonl")
        inv.projects[0].sessions[0].bytes = 10 + 4 // its file in f (10) and one elsewhere (4)
        let rem = RemovalSelection.removables("repo:/r", inv, report: nil)
        let sel = RemovalSelection.toggle("repo:/r|folder:/c/projects/f", in: [], rem)
        #expect(RemovalSelection.bytes(sel, rem) == 15 + 4)
        #expect(RemovalSelection.count(sel, rem) == 2) // the folder, and the transcript's other file
    }

    @Test func symbolicBranchHasNoCheckbox() {
        var inv = custom()
        inv.projects[0].branches.append(BranchInfo(name: "alias", tip: "abc", upstream: nil, upstreamExists: false, merged: true,
                                                   noOwnCommits: false, notInDefault: nil, checkedOutAt: nil, isDefaultLocal: false,
                                                   lastCommitAt: nil, isSymref: true))
        #expect(RemovalSelection.removables("repo:/r", inv, report: nil)["repo:/r|branch:alias"] == nil)
    }

    @Test func goneProjectsMemoryFolderTranscriptsAreRowsOfTheirOwn() {
        let inv = SampleProjects.inventory(now: now), r = SampleReports.attention(now: now)
        let id = "gone:/Users/me/Projects/old-prototype|session:s-proto"
        #expect(ProjectRows.page(ProjectRows.goneId, inv, report: r, now: now).contains { $0.id == id })
        #expect(RemovalSelection.removables(ProjectRows.goneId, inv, report: r)[id] != nil)
    }

    @Test func selectAllSafeSkipsTranscriptsFoldersAndTrackedBranches() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        #expect(RemovalSelection.allSafe(rem) == ["repo:/r|worktree:/r/.claude/worktrees/a", "repo:/r|branch:wa", "repo:/r|branch:m"])
    }

    @Test func groupTicksAllThenNone() {
        let rem = RemovalSelection.removables(shop, SampleProjects.inventory(now: now), report: SampleReports.attention(now: now))
        let kids = rem.keys.filter { $0.contains("|leftover:") }.sorted()
        let on = RemovalSelection.toggleGroup(kids + ["not-tickable"], in: [], rem)
        #expect(on == Set(kids))
        #expect(RemovalSelection.toggleGroup(kids, in: on, rem).isEmpty)
    }

    @Test func itemsRunWorktreesBeforeBranches() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        let items = RemovalSelection.items(RemovalSelection.allSafe(rem), rem)
        #expect(items.first == .worktree(path: "/r/.claude/worktrees/a", repo: "/r"))
    }
}

@Suite struct RemovalSelectionUntickFolderTests {
    @Test func untickingAFolderUnticksItsTranscripts() {
        let t = RemovalSelectionTests()
        let rem = RemovalSelection.removables("repo:/r", t.custom(), report: nil)
        let f = "repo:/r|folder:/c/projects/f"
        let sel = RemovalSelection.toggle(f, in: [], rem)
        #expect(sel.count == 2)
        #expect(RemovalSelection.toggle(f, in: sel, rem).isEmpty)
        // An unrelated ticked row stays.
        let other = "repo:/r|session:S2"
        #expect(RemovalSelection.toggle(f, in: sel.union([other]), rem) == [other])
    }
}

@Suite struct RemovalSelectionSharedTranscriptTests {
    @Test func untickingOneFolderKeepsATranscriptAnotherTickedFolderNeeds() {
        let s = "p|session:S", f1 = "p|folder:/f1", f2 = "p|folder:/f2"
        let rem: [String: Removable] = [
            s: Removable(item: .transcript(sessionId: "S", paths: ["/f1/S.jsonl", "/f2/S.jsonl"]), bytes: 1, safe: true),
            f1: Removable(item: .goneFolder(path: "/f1"), bytes: 1, requires: [s], safe: true),
            f2: Removable(item: .goneFolder(path: "/f2"), bytes: 1, requires: [s], safe: true),
        ]
        let both: Set<String> = [s, f1, f2]
        #expect(RemovalSelection.toggle(f1, in: both, rem) == [s, f2]) // f2 still needs S
        #expect(RemovalSelection.toggle(f2, in: [s, f2], rem).isEmpty)  // last one out takes S along
    }
}
