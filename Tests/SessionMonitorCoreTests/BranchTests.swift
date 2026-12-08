import Foundation
import Testing
@testable import SessionMonitorCore

private func commit(_ repo: URL, _ msg: String) throws {
    _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", msg)
}

private func fixture() throws -> (TempDir, URL) {
    let d = try TempDir()
    let r = d.path("r")
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    _ = try sh(r, "git", "init", "-q", "-b", "main")
    try commit(r, "i")
    // merged: one own commit, then fast-forwarded into main
    _ = try sh(r, "git", "checkout", "-q", "-b", "done"); try commit(r, "d"); _ = try sh(r, "git", "checkout", "-q", "main")
    _ = try sh(r, "git", "merge", "-q", "--ff-only", "done")
    // unmerged: two own commits
    _ = try sh(r, "git", "checkout", "-q", "-b", "wip"); try commit(r, "w1"); try commit(r, "w2"); _ = try sh(r, "git", "checkout", "-q", "main")
    // fresh: created at main, never moved
    _ = try sh(r, "git", "branch", "fresh")
    // squash-merged: own commit squashed into main
    _ = try sh(r, "git", "checkout", "-q", "-b", "sq"); try commit(r, "s"); _ = try sh(r, "git", "checkout", "-q", "main")
    _ = try sh(r, "git", "merge", "-q", "--squash", "sq"); try commit(r, "squash sq")
    // checked out in a worktree
    _ = try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/w", "-b", "inwt")
    return (d, r)
}

@Suite struct BranchTests {
    @Test func classifiesLocalBranches() throws {
        let (d, r) = try fixture()
        defer { withExtendedLifetime(d) {} }
        let wts = try #require(WorktreeList.list(repo: r.path))
        let b = Dictionary(uniqueKeysWithValues: try #require(BranchInspector.list(repo: r.path, worktrees: wts)).map { ($0.name, $0) })
        #expect(BranchInspector.defaultRef(repo: r.path) == "refs/heads/main")
        #expect(b["main"]?.isDefaultLocal == true && b["main"]?.selectable == false)
        #expect(b["done"]?.merged == true && b["done"]?.noOwnCommits == false && b["done"]?.selectable == true)
        #expect(b["wip"]?.merged == false && b["wip"]?.notInDefault == 2)
        #expect(b["fresh"]?.merged == true && b["fresh"]?.noOwnCommits == true && b["fresh"]?.selectable == false)
        #expect(b["sq"]?.merged == false && b["sq"]?.notInDefault == 1) // squash looks unmerged
        #expect(b["inwt"]?.checkedOutAt != nil && b["inwt"]?.selectable == false)
    }

    @Test func remoteDefaultAndTrackedUpstream() throws {
        let (d, r) = try fixture()
        defer { withExtendedLifetime(d) {} }
        let c = d.path("c")
        _ = try sh(d.url, "git", "clone", "-q", r.path, c.path)
        _ = try sh(c, "git", "branch", "-q", "--track", "done", "origin/done")
        let b = try #require(BranchInspector.list(repo: c.path, worktrees: WorktreeList.list(repo: c.path) ?? []))
        #expect(BranchInspector.defaultRef(repo: c.path) == "refs/remotes/origin/main")
        let done = try #require(b.first { $0.name == "done" })
        #expect(done.upstream == "refs/remotes/origin/done" && done.upstreamExists)
        #expect(b.first { $0.name == "main" }?.isDefaultLocal == true)
    }

    @Test func noDefaultBranchMeansNothingMerged() throws {
        let d = try TempDir()
        let r = d.path("r")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        _ = try sh(r, "git", "init", "-q", "-b", "trunk")
        try commit(r, "i")
        _ = try sh(r, "git", "branch", "x")
        let b = try #require(BranchInspector.list(repo: r.path, worktrees: WorktreeList.list(repo: r.path) ?? []))
        #expect(BranchInspector.defaultRef(repo: r.path) == nil)
        #expect(b.allSatisfy { !$0.merged })
    }

    @Test func defaultWithSlashKeepsTheFullName() throws {
        let d = try TempDir()
        let r = d.path("r")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        _ = try sh(r, "git", "init", "-q", "-b", "release/stable")
        try commit(r, "i")
        _ = try sh(r, "git", "branch", "stable")
        _ = try sh(r, "git", "update-ref", "refs/remotes/origin/release/stable", "HEAD")
        _ = try sh(r, "git", "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/release/stable")
        let b = try #require(BranchInspector.list(repo: r.path, worktrees: WorktreeList.list(repo: r.path) ?? []))
        #expect(b.first { $0.name == "release/stable" }?.isDefaultLocal == true)
        #expect(b.first { $0.name == "stable" }?.isDefaultLocal == false)
    }
}
