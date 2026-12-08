import Foundation
import Testing
@testable import SessionMonitorCore

/// A repo with worktrees `a` and `b` under `.claude/worktrees`.
private func repo() throws -> (TempDir, URL) {
    let d = try TempDir()
    let r = d.path("r")
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    try sh(r, "git", "init", "-q", "-b", "main")
    try sh(r, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
    try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/a", "-b", "a")
    try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/b", "-b", "b")
    return (d, r)
}

private func listed(_ r: URL) -> [String] {
    (WorktreeList.list(repo: r.path) ?? []).map { ($0.path as NSString).lastPathComponent }
}

/// Fresh admin files count as recently active: these tests run the clock two hours ahead.
private let later = 7200.0

@Suite struct RemoverWorktreeTests {
    @Test func safeWorktreeGoesToTrashThenItsRecordOnly() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        // Another worktree whose folder is missing (unmounted volume, say) must keep its record.
        try FileManager.default.moveItem(at: r.appendingPathComponent(".claude/worktrees/b"), to: d.path("b-away"))
        let trash = try FakeTrash(d)
        let a = r.appendingPathComponent(".claude/worktrees/a").path
        let res = remover(d, trash, later: later).run([.worktree(path: a, repo: r.path)])
        #expect(res[0].outcome == .removed)
        #expect(trash.moved == [a])
        #expect(listed(r).contains("b") && !listed(r).contains("a"))
    }

    @Test func dirtyOrInUseWorktreeIsSkippedUntouched() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let trash = try FakeTrash(d)
        let a = r.appendingPathComponent(".claude/worktrees/a")
        try "new".write(to: a.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let b = r.appendingPathComponent(".claude/worktrees/b").path
        let subagent = RecheckContext(live: LiveState(sessionIds: ["S1"], unknown: false), liveCwds: [], sessionCwds: [b + "/x"])
        let unknown = RecheckContext(live: LiveState(sessionIds: [], unknown: true), liveCwds: [], sessionCwds: [])
        let r1 = remover(d, trash, later: later).run([.worktree(path: a.path, repo: r.path)])
        let r2 = remover(d, trash, ctx: subagent, later: later).run([.worktree(path: b, repo: r.path)])
        let r3 = remover(d, trash, ctx: unknown, later: later).run([.worktree(path: b, repo: r.path)])
        for (res, blocker) in [(r1, "uncommitted_changes"), (r2, "in_use_by_session"), (r3, "live_sessions_unknown")] {
            guard case .skipped(let why) = res[0].outcome else { Issue.record("not skipped"); continue }
            #expect(why.contains(blocker))
        }
        #expect(trash.moved.isEmpty && listed(r).contains("a") && listed(r).contains("b"))
    }

    @Test func recentlyActiveWorktreeIsSkipped() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let trash = try FakeTrash(d)
        let res = remover(d, trash).run([.worktree(path: r.appendingPathComponent(".claude/worktrees/a").path, repo: r.path)])
        guard case .skipped(let why) = res[0].outcome else { Issue.record("not skipped"); return }
        #expect(why.contains("recently_active"))
    }

    @Test func somethingBackAtThePathKeepsTheRecord() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let fake = try FakeTrash(d)
        let a = r.appendingPathComponent(".claude/worktrees/a")
        var rm = remover(d, fake, later: later)
        rm.trash = { u in
            let to = try fake(u)
            // The clean worktree is back at its path at once (restored from the Trash, say): git would accept
            // it and delete it outright, so the step must not call git.
            try FileManager.default.copyItem(at: to!, to: u)
            return to
        }
        let res = rm.run([.worktree(path: a.path, repo: r.path)])
        guard case .partial(let why) = res[0].outcome else { Issue.record("not partial: \(res[0].outcome)"); return }
        #expect(why.contains("something is at its path again"))
        #expect(listed(r).contains("a"))
        #expect(FileManager.default.fileExists(atPath: a.appendingPathComponent(".git").path)) // git did not delete it
    }

    @Test func worktreeHoldingAnotherWorktreeIsSkipped() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/a/.claude/worktrees/x", "-b", "x")
        let trash = try FakeTrash(d)
        let res = remover(d, trash, later: later).run([.worktree(path: r.appendingPathComponent(".claude/worktrees/a").path, repo: r.path)])
        #expect(res[0].outcome == .skipped("holds another worktree, x"))
        #expect(trash.moved.isEmpty)
    }

    @Test func linkedOrForeignWorktreeIsRefused() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let trash = try FakeTrash(d)
        let l = r.appendingPathComponent(".claude/worktrees/l")
        try FileManager.default.createSymbolicLink(at: l, withDestinationURL: r.appendingPathComponent(".claude/worktrees/a"))
        let clone = r.appendingPathComponent(".claude/worktrees/c")
        try sh(d.url, "git", "clone", "-q", r.path, clone.path) // a clone is not a worktree of r
        let res = remover(d, trash, later: later).run([.worktree(path: l.path, repo: r.path), .worktree(path: clone.path, repo: r.path)])
        #expect(res[0].outcome == .skipped("is a symbolic link"))
        #expect(res[1].outcome == .skipped("not a worktree of \(r.path)"))
        #expect(trash.moved.isEmpty)
    }
}
