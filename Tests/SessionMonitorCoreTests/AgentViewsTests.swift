import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct JSONValueTests {
    @Test func encodesCompactSortedUnescaped() {
        let j = JSON.object(["b": .number(3), "a": .null, "c": .string("x/y")])
        #expect(j.encoded() == #"{"a":null,"b":3,"c":"x/y"}"#)
    }
    @Test func encodesFractionsAndEscapes() {
        #expect(JSON.number(1.5).encoded() == "1.5")
        #expect(JSON.number(.nan).encoded() == "null")
        #expect(JSON.string("a\"b\\c\n\u{01}").encoded() == #""a\"b\\c\n\u0001""#)
    }
    @Test func parsesAndAccesses() {
        #expect(JSON.parse(#"{"id":1,"m":"x"}"#)?["m"]?.stringValue == "x")
        #expect(JSON.parse(#"{"id":1}"#)?["id"]?.doubleValue == 1)
        #expect(JSON.parse(#"{"t":true}"#)?["t"]?.boolValue == true)
        #expect(JSON.parse(#"{"n":1}"#)?["n"]?.boolValue == nil)
        #expect(JSON.parse("nope") == nil)
    }
    @Test func roundTripsNested() {
        let j = JSON.object(["a": .array([.number(1), .array([.string("x"), .null, .bool(false)]), .object(["k": .bool(true)])])])
        #expect(JSON.parse(j.encoded()) == j)
        let d = try? JSONEncoder().encode(j)
        #expect(d.flatMap { try? JSONDecoder().decode(JSON.self, from: $0) } == j)
    }
    @Test func optionalInitsMapNilToNull() {
        #expect(JSON(nil as String?) == .null)
        #expect(JSON(nil as Int?) == .null)
        #expect(JSON(nil as Int64?) == .null)
        #expect(JSON(nil as Double?) == .null)
        #expect(JSON(3 as Int?).encoded() == "3")
        #expect(JSON("s" as String?) == .string("s"))
    }
}

// MARK: - Builders (in memory, no disk)

let fixRoot = "/tmp/agentviews-fixture/app"
let fixNow = base + 100 * 86400

func fixWT(_ name: String, branch: String? = "merged1", blockers: [String] = [], dirty: Int = 0,
           live: Bool = false, size: Int64? = 100) -> WorktreeReport {
    WorktreeReport(path: "\(fixRoot)/.claude/worktrees/\(name)", repo: fixRoot, branch: branch, headOnBranch: branch != nil,
                   dirtyCount: dirty, upstream: nil, ahead: nil, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: size,
                   ageDays: 3, liveSession: live, blockers: blockers)
}

func fixSession(_ id: String, wt: String? = nil, last: Double? = nil, title: String? = nil, cwd: String? = nil,
                paths: [String] = []) -> ProjectSession {
    let w = wt.map { "\(fixRoot)/.claude/worktrees/\($0)" }
    return ProjectSession(id: id, title: title, cwd: cwd ?? w ?? fixRoot, paths: paths, bytes: 10, subagentCount: 2,
                          lastActivity: last, inWindow: true, worktree: w,
                          flags: [HealthFlag(kind: "long_session", detail: "9 h")])
}

func fixLive(_ id: String, status: String = "idle", age: Double = 30 * 3600, cwd: String = fixRoot,
             name: String? = nil) -> LiveSessionReport {
    LiveSessionReport(pid: 1, sessionId: id, name: name, cwd: cwd, entrypoint: nil, status: status, waitingFor: nil,
                      statusAgeSeconds: age, startedAt: nil, version: nil, transcriptFound: true, lastActivity: nil,
                      activeSeconds: nil, maxContextTokens: nil, compactions: nil, openBackgroundTasks: 0, flags: [])
}

func fixBranch(_ name: String, merged: Bool = true, notIn: Int? = nil, defaultLocal: Bool = false) -> BranchInfo {
    BranchInfo(name: name, tip: "abc", upstream: nil, upstreamExists: false, merged: merged, noOwnCommits: false,
               notInDefault: notIn, checkedOutAt: nil, isDefaultLocal: defaultLocal, lastCommitAt: nil)
}

func fixProject(_ name: String = "app", sessions: [ProjectSession] = [], worktrees: [WorktreeReport] = [],
                branches: [BranchInfo] = [fixBranch("merged1"), fixBranch("main", defaultLocal: true)],
                branchesFailed: Bool = false) -> Project {
    let path = name == "app" ? fixRoot : "/tmp/agentviews-fixture/\(name)"
    return Project(id: "repo:\(path)", kind: .repo, name: name, path: path, sessions: sessions, worktrees: worktrees,
                   branches: branches, branchesFailed: branchesFailed, defaultName: "main")
}

func fixReport(live: [LiveSessionReport], tasks: [TaskReport], sessionsDirError: String?) -> Report {
    Report(generatedAt: ISOTime.format(fixNow), claudeDir: "/c", windowDays: 14, thresholds: Thresholds(),
           live: live, staleSessionFiles: [], needsYou: [], backgroundTasks: tasks, health: [], leftovers: nil,
           stats: ScanStats(transcriptsScanned: 0, bytesScanned: 0, bytesRead: 0, scanErrors: 0,
                            openTasksInEndedSessions: 0, durationMs: 0, sessionsDirError: sessionsDirError))
}

func ctx(live: [LiveSessionReport] = [], tasks: [TaskReport] = [], projects: [Project],
         sessionsDirError: String? = nil) -> AgentViews.Context {
    AgentViews.Context(report: fixReport(live: live, tasks: tasks, sessionsDirError: sessionsDirError),
                       inventory: ProjectInventory(projects: projects, generatedAt: fixNow), now: fixNow)
}

/// Small shared scan result: repo project "app" with a live idle session (30 h), an ended session in a
/// worktree with uncommitted changes, and a clean worktree on a merged branch.
enum AgentFixture {
    static func result() -> ScanResult {
        let dirty = fixWT("dirty", branch: "feat", blockers: ["uncommitted_changes"], dirty: 3)
        let clean = fixWT("clean")
        let p = fixProject(
            sessions: [fixSession("LIVE0001", last: fixNow - 30 * 3600, title: "Live one"),
                       fixSession("ENDED001", wt: "dirty", last: fixNow - 2 * 86400, title: "Ended one")],
            worktrees: [dirty, clean],
            branches: [fixBranch("merged1"), fixBranch("feat", merged: false, notIn: 2), fixBranch("main", defaultLocal: true)])
        let c = ctx(live: [fixLive("LIVE0001", name: "n1")], projects: [p])
        return ScanResult(report: c.report, inventory: c.inventory)
    }
}

func listed(_ j: JSON) -> [JSON] { j["sessions"]?.arrayValue ?? [] }
func reasons(_ s: JSON) -> [String] { (s["reasons"]?.arrayValue ?? []).compactMap(\.stringValue) }
func ids(_ j: JSON) -> [String] { listed(j).compactMap { $0["sessionId"]?.stringValue } }

@Suite struct AgentViewsTests {
    func abandoned(_ c: AgentViews.Context, project: String? = nil, idleHours: Double = 24, days: Double? = nil) throws -> JSON {
        try AgentViews.abandonedSessions(c, project: project, idleHours: idleHours, days: days)
    }
    let endedWT = fixProject(sessions: [fixSession("E1", wt: "w", last: fixNow - 86400)],
                             worktrees: [fixWT("w", branch: "merged1", blockers: ["uncommitted_changes"])])

    @Test func riskClasses() {
        #expect(AgentViews.risk([]) == "safe")
        #expect(AgentViews.risk(["live_session"]) == "in_use")
        #expect(AgentViews.risk(["live_session", "unmerged_commits"]) == "work_at_risk")
        #expect(AgentViews.risk(["git_error"]) == "work_at_risk")
        // Checks that could not run are not found work: their own class, below in_use.
        #expect(AgentViews.risk(["submodules_not_checked"]) == "unverified")
        // Unknown merge state may hide local-only commits (no upstream, no default ref): still work at risk.
        #expect(AgentViews.risk(["merge_state_unknown"]) == "work_at_risk")
        #expect(AgentViews.risk(["merge_state_unknown", "submodules_not_checked"]) == "work_at_risk")
        #expect(AgentViews.risk(["submodules_not_checked", "uncommitted_changes"]) == "work_at_risk")
        #expect(AgentViews.risk(["submodules_not_checked", "live_session"]) == "in_use")
    }

    @Test func unmergedJoin() {
        let w = fixWT("w", branch: "b")
        func join(_ b: [BranchInfo], known: Bool = true, w: WorktreeReport = w) -> (blockers: [String], unmerged: Int?) {
            AgentViews.worktreeBlockers(w, branches: b, branchesKnown: known)
        }
        let merged = join([fixBranch("b")])
        #expect(merged.blockers.isEmpty && merged.unmerged == 0)
        let three = join([fixBranch("b", merged: false, notIn: 3)])
        #expect(three.blockers == ["unmerged_commits"] && three.unmerged == 3)
        let unknown = join([fixBranch("b", merged: false, notIn: nil)])
        #expect(unknown.blockers == ["merge_state_unknown"] && unknown.unmerged == nil)
        #expect(join([fixBranch("other")]).blockers == ["merge_state_unknown"])
        #expect(join([fixBranch("b")], known: false).blockers == ["merge_state_unknown"])
        // Commits already in the default branch cannot be lost, even if the upstream is gone or behind.
        let pushedAway = join([fixBranch("b")], w: fixWT("w", branch: "b", blockers: ["unpushed_commits", "uncommitted_changes"]))
        #expect(pushedAway.blockers == ["uncommitted_changes"] && pushedAway.unmerged == 0)
        // The default branch is trivially "merged" into itself (no origin/HEAD): its unpushed commits still count.
        let onMain = join([fixBranch("main", defaultLocal: true)], w: fixWT("w", branch: "main", blockers: ["unpushed_commits"]))
        #expect(onMain.blockers == ["unpushed_commits"])
        let stillAhead = join([fixBranch("b", merged: false, notIn: 2)], w: fixWT("w", branch: "b", blockers: ["unpushed_commits"]))
        #expect(stillAhead.blockers == ["unpushed_commits", "unmerged_commits"])
        let detached = join([], w: fixWT("w", branch: nil))
        #expect(detached.blockers.isEmpty && detached.unmerged == nil)
    }

    @Test func liveIdleOverThreshold() throws {
        let p = fixProject(sessions: [fixSession("L1", last: fixNow)])
        let old = try abandoned(ctx(live: [fixLive("L1", age: 30 * 3600)], projects: [p]))
        #expect(reasons(listed(old)[0]) == ["live_idle"])
        let recent = try abandoned(ctx(live: [fixLive("L1", age: 2 * 3600)], projects: [p]))
        #expect(listed(recent).isEmpty)
        let low = try abandoned(ctx(live: [fixLive("L1", age: 2 * 3600)], projects: [p]), idleHours: 1)
        #expect(ids(low) == ["L1"])
    }

    @Test func waitingCountsAsIdle() throws {
        let p = fixProject(sessions: [fixSession("L1", last: fixNow)])
        let w = try abandoned(ctx(live: [fixLive("L1", status: "waiting", age: 25 * 3600)], projects: [p]))
        #expect(reasons(listed(w)[0]) == ["live_idle"])
        let b = try abandoned(ctx(live: [fixLive("L1", status: "busy", age: 48 * 3600)], projects: [p]))
        #expect(listed(b).isEmpty)
    }

    @Test func stuckTaskOmitsTheCommand() throws {
        let t = TaskReport(id: "t1", sessionId: "L1", sessionName: nil, cwd: fixRoot, tool: "Bash", label: "sleep 999",
                           startedAt: nil, ageSeconds: 7200, state: .stuck, outputPath: nil, outputBytes: nil,
                           outputIdleSeconds: 3600)
        let run = TaskReport(id: "t2", sessionId: "L1", sessionName: nil, cwd: fixRoot, tool: "Bash", label: "make",
                             startedAt: nil, ageSeconds: 5, state: .running, outputPath: nil, outputBytes: nil,
                             outputIdleSeconds: nil)
        let p = fixProject(sessions: [fixSession("L1", last: fixNow)])
        let j = try abandoned(ctx(live: [fixLive("L1", status: "busy", age: 5)], tasks: [t, run], projects: [p]))
        let s = listed(j)[0]
        #expect(reasons(s) == ["stuck_background_task"])
        #expect(s["stuckTasks"]?.arrayValue?.count == 1)
        // The command line can hold secrets: agents get the tool, not the command.
        #expect(s["stuckTasks"]?.arrayValue?[0]["label"] == nil)
        #expect(s["stuckTasks"]?.arrayValue?[0]["tool"]?.stringValue == "Bash")
        #expect(s["stuckTasks"]?.arrayValue?[0]["outputIdleSeconds"]?.doubleValue == 3600)
    }

    @Test func endedWorkLeft() throws {
        let s = listed(try abandoned(ctx(projects: [endedWT])))[0]
        #expect(reasons(s) == ["ended_work_left"])
        #expect(s["worktreeRisk"]?.stringValue == "work_at_risk")
        #expect(s["worktreeBlockers"]?.arrayValue?.compactMap(\.stringValue) == ["uncommitted_changes"])
        #expect(s["idleSeconds"]?.doubleValue == 86400)
        #expect(s["lastActivity"]?.stringValue == ISOTime.format(fixNow - 86400))
    }

    @Test func endedWorktreeLeftWhenClean() throws {
        let p = fixProject(sessions: [fixSession("E1", wt: "w", last: fixNow - 86400)], worktrees: [fixWT("w")])
        let s = listed(try abandoned(ctx(projects: [p])))[0]
        #expect(reasons(s) == ["ended_worktree_left"])
        #expect(s["worktreeRisk"]?.stringValue == "safe")
    }

    @Test func endedWorktreeLeftWhenOnlyUnverified() throws {
        let p = fixProject(sessions: [fixSession("E1", wt: "w", last: fixNow - 86400)],
                           worktrees: [fixWT("w", blockers: ["submodules_not_checked"])])
        let s = listed(try abandoned(ctx(projects: [p])))[0]
        #expect(reasons(s) == ["ended_worktree_left"])
        #expect(s["worktreeRisk"]?.stringValue == "unverified")
    }

    @Test func onlyNewestSessionInWorktree() throws {
        let p = fixProject(sessions: [fixSession("OLD", wt: "w", last: fixNow - 5 * 86400),
                                      fixSession("NEW", wt: "w", last: fixNow - 86400)], worktrees: [fixWT("w")])
        #expect(ids(try abandoned(ctx(projects: [p]))) == ["NEW"])
    }

    @Test func liveSessionInWorktreeSuppressesEnded() throws {
        let cwd = "\(fixRoot)/.claude/worktrees/w/sub"
        let p = fixProject(sessions: [fixSession("E1", wt: "w", last: fixNow - 86400)], worktrees: [fixWT("w")])
        let j = try abandoned(ctx(live: [fixLive("L9", status: "busy", age: 5, cwd: cwd)], projects: [p]))
        #expect(listed(j).isEmpty)
    }

    @Test func unknownLiveStateSuppressesEnded() throws {
        let j = try abandoned(ctx(projects: [endedWT], sessionsDirError: "EACCES"))
        #expect(listed(j).isEmpty)
        #expect(j["liveSessionsKnown"]?.boolValue == false)
        #expect(j["schemaVersion"]?.doubleValue == 1)
    }

    @Test func nullsAreExplicit() throws {
        let j = try abandoned(ctx(projects: [endedWT]))
        let text = listed(j)[0].encoded()
        #expect(text.contains(#""status":null"#))
        #expect(text.contains(#""name":null"#))
    }

    @Test func orderingWorkLeftFirst() throws {
        let p = fixProject(sessions: [fixSession("E1", wt: "w", last: fixNow - 86400), fixSession("L1", last: fixNow)],
                           worktrees: [fixWT("w", blockers: ["uncommitted_changes"])])
        let j = try abandoned(ctx(live: [fixLive("L1", age: 5 * 86400)], projects: [p]))
        #expect(ids(j) == ["E1", "L1"])
    }

    @Test func daysFilter() throws {
        let p = fixProject(sessions: [fixSession("E1", wt: "w", last: fixNow - 40 * 86400)], worktrees: [fixWT("w")])
        #expect(ids(try abandoned(ctx(projects: [p]), days: 30)).isEmpty)
        #expect(ids(try abandoned(ctx(projects: [p]))) == ["E1"])
    }

    @Test func notAWorktreeInNoRepoStillJoinsItsSessions() throws {
        let app = fixProject(sessions: [fixSession("E1", wt: "x", last: fixNow - 86400)])
        let noRepo = Project(id: "norepo", kind: .noRepo, name: "No repo", path: nil,
                             worktrees: [fixWT("x", blockers: ["not_a_worktree"])])
        let c = ctx(projects: [app, noRepo])
        let s = listed(try abandoned(c))
        #expect(s.map { $0["sessionId"]?.stringValue } == ["E1"])
        let first = try #require(s.first)
        #expect(reasons(first) == ["ended_work_left"])
        #expect(first["worktreeRisk"]?.stringValue == "work_at_risk")
        let w = try #require(try AgentViews.worktreesAtRisk(c, project: nil, includeSafe: false)["worktrees"]?.arrayValue?.first)
        #expect(w["sessionCount"]?.doubleValue == 1)
        #expect(w["lastSessionId"]?.stringValue == "E1")
        let item = try AgentViews.getItem(c, sessionId: nil, worktreePath: "\(fixRoot)/.claude/worktrees/x")
        #expect(item["item"]?["sessions"]?.arrayValue?.count == 1)
    }

    @Test func emptyProjectOrPathDoesNotMeanTheCurrentDirectory() throws {
        let cwd = FileManager.default.currentDirectoryPath
        let here = Project(id: "repo:\(cwd)", kind: .repo, name: "here", path: cwd,
                           worktrees: [WorktreeReport(path: cwd, repo: cwd, branch: nil, headOnBranch: true, dirtyCount: 0,
                                                      upstream: nil, ahead: nil, ignoredCount: 0, secretLikeIgnored: [],
                                                      sizeBytes: nil, ageDays: 0, liveSession: false, blockers: [])])
        let c = ctx(projects: [here])
        #expect(throws: AgentViews.ViewError.self) { try AgentViews.projectSummary(c, project: "") }
        #expect(throws: AgentViews.ViewError.self) { try AgentViews.getItem(c, sessionId: nil, worktreePath: "") }
    }

    @Test func daysFilterAppliesToLiveSessionsToo() throws {
        let p = fixProject(sessions: [fixSession("L1", wt: nil, last: fixNow - 40 * 86400)])
        let c = ctx(live: [fixLive("L1")], projects: [p])
        #expect(ids(try abandoned(c)) == ["L1"])
        #expect(ids(try abandoned(c, days: 1)).isEmpty)
    }

    @Test func daysUsesStatusAgeWhenALiveSessionsActivityIsUnknown() throws {
        let c = ctx(live: [fixLive("L9")], projects: [fixProject()]) // idle 30 h, no transcript row
        #expect(ids(try abandoned(c, days: 1)).isEmpty)
        #expect(ids(try abandoned(c, days: 2)) == ["L9"])
        var noAge = fixLive("L8"); noAge.statusAgeSeconds = nil
        let stuck = TaskReport(id: "t", sessionId: "L8", sessionName: nil, cwd: nil, tool: "Bash", label: "x",
                               startedAt: nil, ageSeconds: 9999, state: .stuck, outputPath: nil, outputBytes: nil,
                               outputIdleSeconds: 9999, subagent: nil)
        #expect(ids(try abandoned(ctx(live: [noAge], tasks: [stuck], projects: [fixProject()]), days: 1)) == ["L8"])
        // Busy for 3 days: status age is not inactivity, so it is kept.
        let busy = fixLive("L6", status: "busy", age: 3 * 86400)
        var stuck6 = stuck; stuck6.sessionId = "L6"
        #expect(ids(try abandoned(ctx(live: [busy], tasks: [stuck6], projects: [fixProject()]), days: 2)) == ["L6"])
    }

    @Test func emptyLiveCwdDoesNotOccupyTheServersOwnDirectory() throws {
        let cwd = FileManager.default.currentDirectoryPath
        let wt = WorktreeReport(path: cwd, repo: cwd, branch: nil, headOnBranch: true, dirtyCount: 1, upstream: nil,
                                ahead: nil, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: nil, ageDays: 0,
                                liveSession: false, blockers: ["uncommitted_changes"])
        let s = ProjectSession(id: "E5", title: nil, cwd: cwd, paths: [], bytes: 1, subagentCount: nil,
                               lastActivity: fixNow - 3600, inWindow: true, worktree: cwd, flags: [])
        let p = Project(id: "repo:\(cwd)", kind: .repo, name: "here", path: cwd, sessions: [s], worktrees: [wt])
        let c = ctx(live: [fixLive("L7", cwd: "")], projects: [p])
        #expect(ids(try abandoned(c, project: "here")) == ["E5"])
    }

    @Test func projectFilterAndUnknownProject() throws {
        let other = fixProject("other", sessions: [fixSession("X1", wt: nil, last: fixNow)])
        let c = ctx(projects: [endedWT, other])
        #expect(ids(try abandoned(c, project: "APP")) == ["E1"])
        #expect(ids(try abandoned(c, project: fixRoot)) == ["E1"])
        #expect(throws: AgentViews.ViewError.self) { try abandoned(c, project: "nope") }
        #expect(throws: AgentViews.ViewError(message: #"no project matches "nope""#)) { try abandoned(c, project: "nope") }
    }

    @Test func liveSessionWithoutTranscriptRowHasNullProject() throws {
        let j = try abandoned(ctx(live: [fixLive("L1")], projects: [fixProject()]))
        let s = listed(j)[0]
        #expect(reasons(s) == ["live_idle"])
        #expect(s["project"] == .null && s["projectPath"] == .null && s["worktree"] == .null)
    }

    @Test func worktreesAtRiskDefaultHidesSafe() throws {
        let p = fixProject(
            sessions: [fixSession("S1", wt: "risk", last: fixNow - 3600), fixSession("S0", wt: "risk", last: fixNow - 7200)],
            worktrees: [fixWT("safe"), fixWT("use", blockers: ["live_session"], live: true),
                        fixWT("risk", branch: "feat", blockers: ["uncommitted_changes"], dirty: 2),
                        fixWT("sub", blockers: ["submodules_not_checked"])],
            branches: [fixBranch("merged1"), fixBranch("feat", merged: false, notIn: 4)])
        let c = ctx(projects: [p])
        let j = try AgentViews.worktreesAtRisk(c, project: nil, includeSafe: false)
        let w = j["worktrees"]?.arrayValue ?? []
        #expect(w.compactMap { $0["risk"]?.stringValue } == ["work_at_risk", "in_use", "unverified"])
        #expect(w[0]["unmergedCommits"]?.doubleValue == 4)
        #expect(w[0]["lastSessionId"]?.stringValue == "S1")
        #expect(w[0]["sessionCount"]?.doubleValue == 2)
        #expect(w[0]["blockers"]?.arrayValue?.compactMap(\.stringValue) == ["uncommitted_changes", "unmerged_commits"])
        #expect(w[1]["lastSessionId"] == .null)
        let all = try AgentViews.worktreesAtRisk(c, project: nil, includeSafe: true)
        #expect(all["worktrees"]?.arrayValue?.compactMap { $0["risk"]?.stringValue } == ["work_at_risk", "in_use", "unverified", "safe"])
    }

    @Test func projectSummaryCounts() throws {
        let p = fixProject(
            sessions: [fixSession("L1", last: fixNow), fixSession("E1", wt: "risk", last: fixNow - 86400)],
            worktrees: [fixWT("safe"), fixWT("use", blockers: ["live_session"]), fixWT("risk", blockers: ["uncommitted_changes"]),
                        fixWT("sub", blockers: ["submodules_not_checked"])],
            branches: [fixBranch("merged1"), fixBranch("main", defaultLocal: true), fixBranch("feat", merged: false, notIn: 1)])
        let empty = fixProject("empty", branches: [])
        let j = try AgentViews.projectSummary(ctx(live: [fixLive("L1", age: 5)], projects: [empty, p]), project: nil)
        let list = j["projects"]?.arrayValue ?? []
        #expect(list.count == 1)
        let s = list[0]
        #expect(s["name"]?.stringValue == "app" && s["kind"]?.stringValue == "repo")
        #expect(s["liveSessions"]?.doubleValue == 1)
        #expect(s["abandonedSessions"]?.doubleValue == 1) // E1 only: L1 is busy-ish (5 s)
        #expect(s["worktrees"]?["total"]?.doubleValue == 4)
        #expect(s["worktrees"]?["unverified"]?.doubleValue == 1)
        #expect(s["worktrees"]?["workAtRisk"]?.doubleValue == 1)
        #expect(s["worktrees"]?["inUse"]?.doubleValue == 1)
        #expect(s["worktrees"]?["safe"]?.doubleValue == 1)
        #expect(s["unmergedBranches"]?.doubleValue == 1)
        #expect(s["removableBytes"] != nil)
    }

    @Test func getItemSessionPrefixAndErrors() throws {
        let p = fixProject(sessions: [fixSession("aaaaaaaa-1111", wt: "w", last: fixNow - 86400, title: "T"),
                                      fixSession("aaaaaaaa-2222", last: fixNow - 86400),
                                      fixSession("bbbbbbbb-0001", last: fixNow - 86400)],
                           worktrees: [fixWT("w")])
        let c = ctx(projects: [p])
        let j = try AgentViews.getItem(c, sessionId: "bbbbbbbb", worktreePath: nil)
        #expect(j["kind"]?.stringValue == "session" && j["item"]?["sessionId"]?.stringValue == "bbbbbbbb-0001")
        let exact = try AgentViews.getItem(c, sessionId: "aaaaaaaa-1111", worktreePath: nil)
        let item = exact["item"]
        #expect(item?["title"]?.stringValue == "T")
        #expect(item?["subagentCount"]?.doubleValue == 2 && item?["bytes"]?.doubleValue == 10)
        #expect(item?["inWindow"]?.boolValue == true)
        #expect(item?["flags"]?.arrayValue?[0]["kind"]?.stringValue == "long_session")
        #expect(throws: AgentViews.ViewError.self) { try AgentViews.getItem(c, sessionId: "bbbbbbb", worktreePath: nil) }
        #expect(throws: AgentViews.ViewError(message: "session id prefix is ambiguous")) {
            try AgentViews.getItem(c, sessionId: "aaaaaaaa", worktreePath: nil)
        }
        let both = AgentViews.ViewError(message: "pass exactly one of session_id or worktree_path")
        #expect(throws: both) { try AgentViews.getItem(c, sessionId: "x", worktreePath: "y") }
        #expect(throws: both) { try AgentViews.getItem(c, sessionId: nil, worktreePath: nil) }
        let w = try AgentViews.getItem(c, sessionId: nil, worktreePath: "\(fixRoot)/.claude/worktrees/w")
        #expect(w["kind"]?.stringValue == "worktree")
        #expect(w["item"]?["sessions"]?.arrayValue?[0]["sessionId"]?.stringValue == "aaaaaaaa-1111")
        #expect(throws: AgentViews.ViewError.self) { try AgentViews.getItem(c, sessionId: nil, worktreePath: "/nope") }
    }

    @Test func noTranscriptTextOrPaths() throws {
        let tp = "/tmp/x/.claude/projects/-a/S.jsonl"
        let p = fixProject(sessions: [fixSession("E1", wt: "w", last: fixNow - 86400, paths: [tp])],
                           worktrees: [fixWT("w", blockers: ["uncommitted_changes"])])
        let c = ctx(live: [fixLive("L1")], projects: [p])
        let all = [try abandoned(c), try AgentViews.worktreesAtRisk(c, project: nil, includeSafe: true),
                   try AgentViews.projectSummary(c, project: nil),
                   try AgentViews.getItem(c, sessionId: "E1", worktreePath: nil),
                   try AgentViews.getItem(c, sessionId: nil, worktreePath: "\(fixRoot)/.claude/worktrees/w")]
        for j in all { #expect(!j.encoded().contains(".jsonl")) }
    }

    @Test func fixtureIsUsable() throws {
        let r = AgentFixture.result()
        let c = AgentViews.Context(report: r.report, inventory: r.inventory!, now: fixNow)
        let j = try abandoned(c)
        #expect(Set(ids(j)) == ["LIVE0001", "ENDED001"])
    }
}
