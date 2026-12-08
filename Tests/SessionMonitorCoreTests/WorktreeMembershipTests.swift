import Foundation
import Testing
@testable import SessionMonitorCore

private func repoWithWorktree() throws -> (dir: TempDir, repo: URL, wt: URL) {
    let d = try TempDir()
    let repo = d.path("r")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    _ = try sh(repo, "git", "init", "-q", "-b", "main")
    _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
    _ = try sh(repo, "git", "worktree", "add", "-q", ".claude/worktrees/a", "-b", "a")
    return (d, repo, repo.appendingPathComponent(".claude/worktrees/a"))
}

@Suite struct WorktreeMembershipTests {
    @Test func parsesPorcelainZ() {
        let z = "worktree /r\0HEAD abc\0branch refs/heads/main\0\0worktree /r/.claude/worktrees/a\0HEAD def\0detached\0locked because\0\0"
        let e = WorktreeList.parse(z)
        #expect(e.map(\.path) == ["/r", "/r/.claude/worktrees/a"])
        #expect(e[0].branch == "refs/heads/main" && !e[0].locked)
        #expect(e[1].branch == nil && e[1].locked && e[1].head == "def")
    }

    @Test func listsRealWorktrees() throws {
        let (d, repo, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let e = try #require(WorktreeList.list(repo: repo.path))
        #expect(e.map { WorktreeInspector.resolved($0.path) }.contains(WorktreeInspector.resolved(wt.path)))
    }

    @Test func adminDirFollowsGitdirLineAbsoluteAndRelative() throws {
        let d = try TempDir()
        try d.write("wt/.git", "gitdir: /x/.git/worktrees/a-1\n")
        #expect(WorktreeList.adminDir(worktree: d.path("wt").path) == "/x/.git/worktrees/a-1")
        try d.write("wt2/.git", "gitdir: ../r/.git/worktrees/b\n")
        #expect(WorktreeList.adminDir(worktree: d.path("wt2").path)
                == URL(fileURLWithPath: d.path("r/.git/worktrees/b").path).standardizedFileURL.path)
        #expect(WorktreeList.adminDir(worktree: d.path("none").path) == nil)
        try d.write("wt3/.git", "gitdir: /x/.git/worktrees/a\r\n")
        #expect(WorktreeList.adminDir(worktree: d.path("wt3").path) == "/x/.git/worktrees/a")
    }

    @Test func memberWorktreeIsNotBlockedByMembership() throws {
        let (d, repo, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970,
                                          membership: .entries(WorktreeList.list(repo: repo.path) ?? []))
        #expect(!r.blockers.contains("not_a_worktree"))
        #expect(!r.blockers.contains("locked"))
    }

    @Test func lockedWorktreeIsBlocked() throws {
        let (d, repo, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        _ = try sh(repo, "git", "worktree", "lock", wt.path)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970,
                                          membership: .entries(WorktreeList.list(repo: repo.path) ?? []))
        #expect(r.blockers.contains("locked"))
    }

    @Test func cloneUnderWorktreesIsNotAWorktree() throws {
        let (d, repo, _) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let clone = repo.appendingPathComponent(".claude/worktrees/clone")
        _ = try sh(d.url, "git", "clone", "-q", repo.path, clone.path)
        let r = WorktreeInspector.inspect(clone, liveCwds: [], now: Date().timeIntervalSince1970,
                                          membership: .entries(WorktreeList.list(repo: repo.path) ?? []))
        #expect(r.blockers.contains("not_a_worktree"))
    }

    @Test func failedListingBlocksAsNotAWorktree() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970, membership: .failed)
        #expect(r.blockers.contains("not_a_worktree"))
    }

    @Test func sessionCwdInsideWorktreeBlocks() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970,
                                          sessionCwds: [wt.appendingPathComponent("src").path])
        #expect(r.blockers.contains("in_use_by_session"))
        #expect(!r.liveSession)
    }

    @Test func recentGitActivityBlocksOnlyWhenAsked() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let now = Date().timeIntervalSince1970
        #expect(!WorktreeInspector.inspect(wt, liveCwds: [], now: now).blockers.contains("recently_active"))
        #expect(WorktreeInspector.inspect(wt, liveCwds: [], now: now, activeWindow: 1800).blockers.contains("recently_active"))
        // An hour later the same admin files are old.
        #expect(!WorktreeInspector.inspect(wt, liveCwds: [], now: now + 3600, activeWindow: 1800).blockers.contains("recently_active"))
    }

    @Test func missingAdminDirCountsAsRecentlyActive() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        try "gitdir: /nonexistent/.git/worktrees/a\n".write(to: wt.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970 + 3600, activeWindow: 1800)
        #expect(r.blockers.contains("recently_active"))
    }

    @Test func newBlockersHaveAnOrder() {
        #expect(WorktreeSafety.ordered(["not_a_worktree", "locked", "recently_active", "in_use_by_session", "uncommitted_changes"])
                == ["uncommitted_changes", "in_use_by_session", "recently_active", "locked", "not_a_worktree"])
    }

    @Test func gitErrorKeepsTheNewBlockers() {
        var f = WorktreeFacts(dirtyCount: 0, headOnBranch: true, upstream: nil, ahead: nil, secretLikeIgnored: [],
                              liveSession: false, gitError: true)
        f.notAWorktree = true
        f.recentlyActive = true
        #expect(WorktreeSafety.blockers(f) == ["git_error", "recently_active", "not_a_worktree"])
    }
}
