import Foundation
import Testing
@testable import SessionMonitorCore

/// What the page shows between a removal and the end of the next full scan.
@Suite struct RemovalPruneTests {
    func fs(_ id: String, _ path: String, _ bytes: Int64) -> FolderSession {
        FolderSession(id: id, path: path, cwd: "/x/gone", cwdState: .gone, bytes: bytes, lastModified: 1)
    }
    func session(_ id: String, _ paths: [String], _ bytes: Int64) -> ProjectSession {
        ProjectSession(id: id, title: nil, cwd: "/x/gone", paths: paths, bytes: bytes, subagentCount: nil, lastActivity: 1,
                       inWindow: false, worktree: nil, flags: [])
    }
    func inv(_ p: [Project]) -> ProjectInventory { ProjectInventory(projects: p, generatedAt: 0) }
    func done(_ i: RemovalItem, _ o: RemovalOutcome = .removed) -> RemovalResult { RemovalResult(item: i, outcome: o) }

    @Test func skippedItemsStay() {
        let l = SessionLeftover(kind: .sessionEnv, sessionId: "S", path: "/c/session-env/S", bytes: 1, lastModified: nil)
        let p = Project(id: "repo:/r", kind: .repo, name: "r", path: "/r", sessions: [session("S", ["/p/f/S.jsonl"], 5)], leftovers: [l])
        let out = inv([p]).removing([done(.leftover(kind: .sessionEnv, sessionId: "S", path: l.path), .skipped("is in use")),
                                     done(.transcript(sessionId: "S", paths: ["/p/f/S.jsonl"]), .partial("moved 1 of 2"))])
        #expect(out.projects[0].leftovers == [l])
        #expect(out.projects[0].sessions.count == 1)
    }

    @Test func branchesAndLeftoversGoOnlyFromTheirOwnPlace() {
        func b(_ n: String) -> BranchInfo {
            BranchInfo(name: n, tip: "t", upstream: nil, upstreamExists: false, merged: true, noOwnCommits: false, notInDefault: nil,
                       checkedOutAt: nil, isDefaultLocal: false, lastCommitAt: nil)
        }
        let l = SessionLeftover(kind: .fileHistory, sessionId: "S", path: "/c/file-history/S", bytes: 1, lastModified: nil)
        let out = inv([Project(id: "repo:/a", kind: .repo, name: "a", path: "/a", branches: [b("x"), b("y"), b("z")], leftovers: [l]),
                       Project(id: "repo:/b", kind: .repo, name: "b", path: "/b", branches: [b("x")])])
            .removing([done(.branch(repo: "/a", name: "x", tip: "t", afterWorktree: nil)),
                       done(.branch(repo: "/a", name: "y", tip: "t", afterWorktree: nil), .partial("branch deleted; settings stay")),
                       done(.leftover(kind: .fileHistory, sessionId: "S", path: l.path))])
        #expect(out.projects[0].branches.map(\.name) == ["z"])
        #expect(out.projects[0].leftovers.isEmpty)
        #expect(out.projects[1].branches.map(\.name) == ["x"])
    }

    @Test func transcriptLeavesItsFolderToo() {
        let f = FolderInventory(name: "f", path: "/p/f", sessions: [fs("A", "/p/f/A.jsonl", 10), fs("B", "/p/f/B.jsonl", 20)],
                                hasMemory: false, sizeBytes: 35)
        let p = Project(id: "gone:/x/gone", kind: .gone, name: "gone", path: "/x/gone",
                        sessions: [session("A", ["/p/f/A.jsonl"], 10), session("B", ["/p/f/B.jsonl"], 20)], folders: [f])
        let a = done(.transcript(sessionId: "A", paths: ["/p/f/A.jsonl"]))
        let one = inv([p]).removing([a])
        #expect(one.projects[0].sessions.map(\.id) == ["B"])
        #expect(one.projects[0].folders[0].sessions.map(\.id) == ["B"])
        #expect(one.projects[0].folders[0].sizeBytes == 25)
        // The last one takes the folder row and the gone project along (a scan lists neither).
        #expect(inv([p]).removing([a, done(.transcript(sessionId: "B", paths: ["/p/f/B.jsonl"]))]).projects.isEmpty)
    }

    @Test func goneFolderTakesItsTranscriptsButNotTheirOtherCopy() {
        let f = FolderInventory(name: "f", path: "/p/f", sessions: [fs("A", "/p/f/A.jsonl", 10), fs("B", "/p/f/B.jsonl", 20)],
                                hasMemory: false, sizeBytes: 30)
        let repo = Project(id: "repo:/r", kind: .repo, name: "r", path: "/r",
                           sessions: [session("A", ["/p/f/A.jsonl"], 10), session("B", ["/p/f/B.jsonl", "/p/g/B.jsonl"], 27)],
                           folders: [f])
        let out = inv([repo]).removing([done(.goneFolder(path: "/p/f"))]).projects[0]
        #expect(out.folders.isEmpty)
        #expect(out.sessions.map(\.id) == ["B"])
        #expect(out.sessions[0].paths == ["/p/g/B.jsonl"])
        #expect(out.sessions[0].bytes == 7)
    }

    @Test func worktreesLeaveTheReportAndItsTotals() throws {
        let l = try #require(SampleReports.attention(now: base).leftovers)
        let w = try #require(l.worktrees.first { $0.safeToRemove && $0.sizeBytes != nil })
        let item = RemovalItem.worktree(path: w.path, repo: w.repo)
        let out = l.removing([done(item, .partial("folder moved to the Trash; git still lists the worktree"))])
        #expect(out.worktrees.map(\.path) == l.worktrees.map(\.path).filter { $0 != w.path })
        #expect(out.safeWorktreeBytes == l.safeWorktreeBytes - w.sizeBytes!)
        #expect(out.worktreeBytes == out.worktrees.reduce(0) { $0 + ($1.sizeBytes ?? 0) })
        let p = Project(id: "repo:/r", kind: .repo, name: "r", path: "/r", worktrees: l.worktrees)
        #expect(inv([p]).removing([done(item)]).projects[0].worktrees.map(\.path).contains(w.path) == false)
        #expect(l.removing([done(item, .skipped("no longer safe"))]).worktrees.count == l.worktrees.count)
    }
}
