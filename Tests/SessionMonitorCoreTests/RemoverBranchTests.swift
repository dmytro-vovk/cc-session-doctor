import Foundation
import Testing
@testable import SessionMonitorCore

private func commit(_ dir: URL, _ msg: String) throws {
    try sh(dir, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", msg)
}

/// main; `done` merged with its own commit and upstream settings; `fresh` never moved; `wb` checked out in
/// worktree `w`, with its own commit, fast-forwarded into main.
private func repo() throws -> (TempDir, URL) {
    let d = try TempDir()
    let r = d.path("r")
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    try sh(r, "git", "init", "-q", "-b", "main")
    try commit(r, "i")
    try sh(r, "git", "checkout", "-q", "-b", "done"); try commit(r, "d"); try sh(r, "git", "checkout", "-q", "main")
    try sh(r, "git", "merge", "-q", "--ff-only", "done")
    try sh(r, "git", "config", "branch.done.remote", "origin")
    try sh(r, "git", "config", "branch.done.merge", "refs/heads/done")
    try sh(r, "git", "config", "branch.done.x.remote", "origin") // another branch's section: stays
    try sh(r, "git", "branch", "fresh")
    try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/w", "-b", "wb")
    try commit(r.appendingPathComponent(".claude/worktrees/w"), "own")
    try sh(r, "git", "merge", "-q", "--ff-only", "wb")
    return (d, r)
}

private func tip(_ r: URL, _ b: String) throws -> String {
    try sh(r, "git", "rev-parse", b).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func hasRef(_ r: URL, _ b: String) -> Bool { (try? sh(r, "git", "rev-parse", "--verify", "-q", "refs/heads/" + b)) != nil }

@Suite struct RemoverBranchTests {
    @Test func mergedBranchAndItsSettingsGo() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let res = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "done", tip: try tip(r, "done"), afterWorktree: nil)])
        #expect(res[0].outcome == .removed)
        #expect(!hasRef(r, "done"))
        #expect((try? sh(r, "git", "config", "--get", "branch.done.remote")) == nil)
        #expect((try? sh(r, "git", "config", "--get", "branch.done.x.remote")) != nil)
    }

    @Test func movedTipIsNotDeleted() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let old = try tip(r, "done")
        try sh(r, "git", "update-ref", "refs/heads/done", try tip(r, "main")) // moved, still merged
        let res = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "done", tip: old, afterWorktree: nil)])
        #expect(res[0].outcome == .skipped("moved since the preview"))
        #expect(hasRef(r, "done"))
    }

    @Test func checkedOutNoOwnCommitsAndDefaultAreSkipped() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let res = remover(d, try FakeTrash(d)).run([
            .branch(repo: r.path, name: "wb", tip: try tip(r, "wb"), afterWorktree: nil),
            .branch(repo: r.path, name: "fresh", tip: try tip(r, "fresh"), afterWorktree: nil),
            .branch(repo: r.path, name: "main", tip: try tip(r, "main"), afterWorktree: nil),
        ])
        #expect(res.map(\.outcome) == [.skipped("checked out in w"), .skipped("has no own commits"), .skipped("checked out in r")])
        #expect(hasRef(r, "wb") && hasRef(r, "fresh") && hasRef(r, "main"))
    }

    @Test func worktreesOwnBranchGoesOnlyAfterItsWorktree() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let w = r.appendingPathComponent(".claude/worktrees/w")
        let items: [RemovalItem] = [.branch(repo: r.path, name: "wb", tip: try tip(r, "wb"), afterWorktree: w.path),
                                    .worktree(path: w.path, repo: r.path)]
        // Dirty worktree: it stays, so its branch stays.
        try "x".write(to: w.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let blocked = remover(d, try FakeTrash(d), later: 7200).run(items)
        #expect(blocked[1].outcome == .skipped("its worktree w was not removed"))
        #expect(hasRef(r, "wb"))
        try FileManager.default.removeItem(at: w.appendingPathComponent("new.txt")) // test fixture only
        let res = remover(d, try FakeTrash(d), later: 7200).run(items)
        #expect(res.map(\.outcome) == [.removed, .removed])
        #expect(!hasRef(r, "wb"))
    }

    @Test func hooksNeverRun() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let marker = d.path("HOOKRAN").path
        try d.write("r/.git/hooks/reference-transaction", "#!/bin/sh\ntouch '\(marker)'\n")
        try sh(r, "chmod", "+x", ".git/hooks/reference-transaction")
        _ = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "done", tip: try tip(r, "done"), afterWorktree: nil)])
        #expect(!hasRef(r, "done"))
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test func symbolicBranchIsNeverOfferedOrDeleted() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        try sh(r, "git", "symbolic-ref", "refs/heads/alias", "refs/heads/main")
        let alias = try #require(BranchInspector.list(repo: r.path, worktrees: WorktreeList.list(repo: r.path) ?? [])?.first { $0.name == "alias" })
        #expect(alias.isSymref && !alias.selectable)
        let res = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "alias", tip: try tip(r, "main"), afterWorktree: nil)])
        #expect(res[0].outcome == .skipped("is a symbolic ref"))
        #expect(hasRef(r, "main") && hasRef(r, "alias"))
    }

    @Test func configSectionMatchesTheWholeName() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        #expect(BranchConfig.hasSection(repo: r.path, branch: "done"))
        try sh(r, "git", "config", "--remove-section", "branch.done")
        #expect(!BranchConfig.hasSection(repo: r.path, branch: "done")) // `branch.done.x.remote` is another branch's
        #expect(BranchConfig.hasSection(repo: r.path, branch: "done.x"))
    }
}
