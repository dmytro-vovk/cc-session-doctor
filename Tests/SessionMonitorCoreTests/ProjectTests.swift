import Foundation
import Testing
@testable import SessionMonitorCore

private func mkRepo(_ u: URL) throws {
    try FileManager.default.createDirectory(at: u.appendingPathComponent(".git"), withIntermediateDirectories: true)
}

@Suite struct ProjectAssignerTests {
    @Test func rulesInOrder() throws {
        let d = try TempDir()
        let repo = d.path("p/app")
        try mkRepo(repo)
        let r = WorktreeInspector.resolved(repo.path)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        // A worktree's .git is a file: rule 1 assigns it to the repo, even when the folder is gone.
        try d.write("p/app/.claude/worktrees/w/.git", "gitdir: x\n")
        #expect(ProjectAssigner.assign(repo.appendingPathComponent("src").path, repos: [r]) == .repo(r))
        #expect(ProjectAssigner.assign(repo.appendingPathComponent(".claude/worktrees/w/x").path, repos: [r]) == .repo(r))
        #expect(ProjectAssigner.assign(repo.appendingPathComponent(".claude/worktrees/gone-one").path, repos: [r]) == .repo(r))
        // Walk-up steps over a .git file (submodule or outside worktree) to the enclosing repo.
        try d.write("p/app/vendor/sub/.git", "gitdir: y\n")
        #expect(ProjectAssigner.assign(repo.appendingPathComponent("vendor/sub").path, repos: [r]) == .repo(r))
        // An unknown repo reached by walk-up is a project too.
        try mkRepo(d.path("other"))
        #expect(ProjectAssigner.assign(d.path("other/x").path, repos: [r]) == .repo(WorktreeInspector.resolved(d.path("other").path)))
        // Gone, no repo above: a gone project keyed by the path.
        let gone = d.path("deleted/proj").path
        #expect(ProjectAssigner.assign(gone, repos: [r]) == .gone(gone))
        // Existing, no repo: no repo. Unknown cwd: no repo.
        try FileManager.default.createDirectory(at: d.path("plain"), withIntermediateDirectories: true)
        #expect(ProjectAssigner.assign(d.path("plain").path, repos: [r]) == .noRepo)
        #expect(ProjectAssigner.assign(nil, repos: [r]) == .noRepo)
    }

    @Test func symlinkedRepoPathIsOneProject() throws {
        let d = try TempDir()
        try mkRepo(d.path("real"))
        try FileManager.default.createSymbolicLink(at: d.path("alias"), withDestinationURL: d.path("real"))
        let r = WorktreeInspector.resolved(d.path("real").path)
        #expect(ProjectAssigner.assign(d.path("alias/sub").path, repos: [r]) == .repo(r))
    }

    @Test func reposAreFoundOneLevelDeep() throws {
        let d = try TempDir()
        try mkRepo(d.path("a"))
        try mkRepo(d.path("group/b"))
        try FileManager.default.createDirectory(at: d.path("notrepo"), withIntermediateDirectories: true)
        let found = Set(ProjectAssigner.repos(projectsDir: d.url).map { ($0 as NSString).lastPathComponent })
        #expect(found == ["a", "b"])
    }
}

@Suite struct ProjectBuilderTests {
    func input(_ repo: String) -> ProjectBuilder.Input {
        var main = TranscriptSummary(sessionId: "S1", path: "/c/projects/-app/S1.jsonl")
        main.cwd = repo; main.cwds = [repo]; main.bytes = 100; main.subagentBytes = 50; main.subagentCount = 1; main.lastTimestamp = 10
        let folder = FolderInventory(name: "-app", path: "/c/projects/-app", sessions: [
            FolderSession(id: "S1", path: "/c/projects/-app/S1.jsonl", cwd: repo, cwdState: .exists, bytes: 150, lastModified: 10),
            FolderSession(id: "S2", path: "/c/projects/-app/S2.jsonl", cwd: repo + "/.claude/worktrees/w", cwdState: .gone, bytes: 70, lastModified: 5),
        ], hasMemory: false, sizeBytes: 220)
        let goneFolder = FolderInventory(name: "-old", path: "/c/projects/-old", sessions: [
            FolderSession(id: "S3", path: "/c/projects/-old/S3.jsonl", cwd: "/gone/old", cwdState: .gone, bytes: 30, lastModified: 1),
        ], hasMemory: false, sizeBytes: 30)
        return ProjectBuilder.Input(
            summaries: [main], folders: [folder, goneFolder], worktrees: [], repos: [repo],
            branches: [repo: []], branchesFailed: [], leftovers: [
                SessionLeftover(kind: .fileHistory, sessionId: "S2", path: "/c/file-history/S2", bytes: 9, lastModified: nil),
                SessionLeftover(kind: .sessionEnv, sessionId: "S9", path: "/c/session-env/S9", bytes: 0, lastModified: nil),
            ], healthFlags: [:], assign: { p, _ in
                guard let p else { return .noRepo }
                return p.hasPrefix(repo) ? .repo(repo) : .gone(p)
            })
    }

    @Test func groupsByProject() throws {
        let inv = ProjectBuilder.build(input("/r/app"), now: 100, title: { _ in nil })
        let app = try #require(inv.projects.first { $0.id == "repo:/r/app" })
        #expect(app.sessions.map(\.id).sorted() == ["S1", "S2"])
        #expect(app.sessions.first { $0.id == "S1" }?.bytes == 150)       // the file and its folder
        #expect(app.sessions.first { $0.id == "S1" }?.inWindow == true)
        #expect(app.sessions.first { $0.id == "S2" }?.worktree == "/r/app/.claude/worktrees/w")
        #expect(app.leftovers.map(\.sessionId) == ["S2"])
        let gone = try #require(inv.projects.first { $0.kind == .gone })
        #expect(gone.folders.map(\.name) == ["-old"] && gone.name == "old")
        #expect(inv.projects.first { $0.kind == .noRepo }?.leftovers.map(\.sessionId) == ["S9"]) // orphan
    }

    @Test func unknownCwdFolderGoesToNoRepo() {
        var i = input("/r/app")
        i.folders.append(FolderInventory(name: "-x", path: "/c/projects/-x", sessions: [
            FolderSession(id: "S7", path: "/c/projects/-x/S7.jsonl", cwd: nil, cwdState: .undetermined, bytes: 1, lastModified: 1),
        ], hasMemory: false, sizeBytes: 1))
        i.folders.append(FolderInventory(name: "-vol", path: "/c/projects/-vol", sessions: [
            FolderSession(id: "S8", path: "/c/projects/-vol/S8.jsonl", cwd: "/Volumes/Off/x", cwdState: .undetermined, bytes: 1, lastModified: 1),
        ], hasMemory: false, sizeBytes: 1))
        let inv = ProjectBuilder.build(i, now: 100, title: { _ in nil })
        #expect(inv.projects.first { $0.kind == .noRepo }?.folders.map(\.name).sorted() == ["-vol", "-x"])
    }

    @Test func undeterminedSessionCwdIsNoRepoNotGone() throws {
        var i = input("/r/app")
        i.folders.append(FolderInventory(name: "-vol", path: "/c/projects/-vol", sessions: [
            FolderSession(id: "S8", path: "/c/projects/-vol/S8.jsonl", cwd: "/Volumes/Off/x", cwdState: .undetermined, bytes: 1, lastModified: 1),
        ], hasMemory: false, sizeBytes: 1))
        let inv = ProjectBuilder.build(i, now: 100, title: { _ in nil })
        let noRepo = try #require(inv.projects.first { $0.kind == .noRepo })
        #expect(noRepo.sessions.map(\.id) == ["S8"])
        #expect(!inv.projects.contains { $0.id == "gone:/Volumes/Off/x" })
    }

    @Test func defaultBranchNameIsKeptOnTheProject() throws {
        var i = input("/r/app")
        i.defaults = ["/r/app": "master"]
        let app = try #require(ProjectBuilder.build(i, now: 100, title: { _ in nil }).projects.first { $0.id == "repo:/r/app" })
        #expect(app.defaultName == "master")
    }

    @Test func branchesAreOrderedMergedNoOwnUnmerged() {
        func b(_ n: String, merged: Bool, noOwn: Bool = false, def: Bool = false) -> BranchInfo {
            BranchInfo(name: n, tip: "0", upstream: nil, upstreamExists: false, merged: merged, noOwnCommits: noOwn,
                       notInDefault: merged ? nil : 1, checkedOutAt: nil, isDefaultLocal: def, lastCommitAt: nil)
        }
        var i = input("/r/app")
        i.branches = ["/r/app": [b("a-wip", merged: false), b("main", merged: true, def: true), b("b-fresh", merged: true, noOwn: true), b("c-done", merged: true)]]
        let app = ProjectBuilder.build(i, now: 100, title: { _ in nil }).projects.first { $0.id == "repo:/r/app" }!
        #expect(app.branches.map(\.name) == ["c-done", "main", "b-fresh", "a-wip"])
    }

    @Test func duplicateSessionIdIsOneRowWithBothFiles() throws {
        var i = input("/r/app")
        i.folders.append(FolderInventory(name: "-app2", path: "/c/projects/-app2", sessions: [
            FolderSession(id: "S1", path: "/c/projects/-app2/S1.jsonl", cwd: "/r/app", cwdState: .exists, bytes: 5, lastModified: 2),
        ], hasMemory: false, sizeBytes: 5))
        let app = try #require(ProjectBuilder.build(i, now: 100, title: { _ in nil }).projects.first { $0.id == "repo:/r/app" })
        #expect(app.sessions.filter { $0.id == "S1" }.count == 1)
        #expect(app.sessions.first { $0.id == "S1" }?.paths.count == 2)
        #expect(app.sessions.first { $0.id == "S1" }?.bytes == 155) // each file counted once
    }

    @Test func removableBytesRespectLiveState() throws {
        let inv = ProjectBuilder.build(input("/r/app"), now: 100, title: { _ in nil })
        let app = try #require(inv.projects.first { $0.id == "repo:/r/app" })
        let none = LiveState(sessionIds: [], unknown: false)
        #expect(app.removableBytes(none) == 150 + 70 + 9)
        #expect(app.removableBytes(LiveState(sessionIds: ["S1"], unknown: false)) == 70 + 9)
        #expect(app.removableBytes(LiveState(sessionIds: [], unknown: true)) == 0) // nothing session-bound when unknown
    }

    @Test func titleIsReadOnlyFromCustomTitleFile() throws {
        let d = try TempDir()
        try d.writeJSONL("p/S1.jsonl", [userPrompt(0)])
        try d.write("p/S1/custom-title.json", #"{"customTitle":"Fix the thing"}"#)
        #expect(ProjectBuilder.readTitle(transcriptPath: d.path("p/S1.jsonl").path) == "Fix the thing")
        #expect(ProjectBuilder.readTitle(transcriptPath: d.path("p/S2.jsonl").path) == nil)
    }

    @Test func linkedTitleFileIsNotRead() throws {
        let d = try TempDir()
        try d.write("elsewhere/t.json", #"{"customTitle":"Secret"}"#)
        try FileManager.default.createDirectory(at: d.path("p/S1"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.path("p/S1/custom-title.json"), withDestinationURL: d.path("elsewhere/t.json"))
        #expect(ProjectBuilder.readTitle(transcriptPath: d.path("p/S1.jsonl").path) == nil)
    }
}

@Suite struct DuplicateIdCwdStateTests {
    func build(summaryFile: String) -> ProjectInventory {
        var sum = TranscriptSummary(sessionId: "D", path: "/c/projects/\(summaryFile)/D.jsonl")
        sum.cwd = summaryFile == "-b" ? "/Volumes/Off/x" : "/r/app"; sum.lastTimestamp = 10
        let a = FolderInventory(name: "-a", path: "/c/projects/-a", sessions: [
            FolderSession(id: "D", path: "/c/projects/-a/D.jsonl", cwd: "/r/app", cwdState: .exists, bytes: 1, lastModified: 5)],
            hasMemory: false, sizeBytes: 1)
        let b = FolderInventory(name: "-b", path: "/c/projects/-b", sessions: [
            FolderSession(id: "D", path: "/c/projects/-b/D.jsonl", cwd: "/Volumes/Off/x", cwdState: .undetermined, bytes: 1, lastModified: 5)],
            hasMemory: false, sizeBytes: 1)
        let i = ProjectBuilder.Input(summaries: [sum], folders: [a, b], worktrees: [], repos: ["/r/app"], branches: [:],
                                     branchesFailed: [], leftovers: [], healthFlags: [:],
                                     assign: { p, _ in (p ?? "").hasPrefix("/r/app") ? .repo("/r/app") : .gone(p ?? "") })
        return ProjectBuilder.build(i, now: 100, title: { _ in nil })
    }

    @Test func undeterminedSummaryFileMeansNoRepoNotGone() {
        let inv = build(summaryFile: "-b")
        #expect(inv.projects.first { $0.id == "norepo" }?.sessions.map(\.id) == ["D"])
        #expect(inv.projects.contains { $0.kind == .gone } == false)
        #expect(inv.projects.first { $0.id == "repo:/r/app" }?.sessions.isEmpty == true)
    }

    @Test func existingSummaryFileAssignsByItsCwd() {
        let inv = build(summaryFile: "-a")
        #expect(inv.projects.first { $0.id == "repo:/r/app" }?.sessions.map(\.id) == ["D"])
        #expect(inv.projects.first { $0.id == "norepo" }?.sessions.isEmpty == true)
    }
}

@Suite struct LinkedSessionFolderTitleTests {
    @Test func linkedSessionFolderIsNotRead() throws {
        let d = try TempDir()
        try d.write("elsewhere/custom-title.json", #"{"customTitle":"Secret"}"#)
        try FileManager.default.createDirectory(at: d.path("p"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.path("p/S1"), withDestinationURL: d.path("elsewhere"))
        #expect(ProjectBuilder.readTitle(transcriptPath: d.path("p/S1.jsonl").path) == nil)
    }
}

@Suite struct BranchWorktreeInputTests {
    let e = WorktreeEntry(path: "/r", head: nil, branch: "refs/heads/main", locked: false, bare: false)

    @Test func membershipEntriesAreUsedWithoutAnotherListing() {
        let got = Scanner.worktreesForBranches(.entries([e]), list: { Issue.record("must not list"); return nil })
        #expect(got == [e])
    }

    @Test func fallbackListingIsUsedWhenMembershipIsNotEntries() {
        #expect(Scanner.worktreesForBranches(.failed, list: { [self.e] }) == [e])
        #expect(Scanner.worktreesForBranches(nil, list: { [self.e] }) == [e])
    }

    @Test func bothFailingMeansNoBranchListing() {
        #expect(Scanner.worktreesForBranches(.failed, list: { nil }) == nil)
        #expect(Scanner.worktreesForBranches(nil, list: { nil }) == nil)
    }
}
