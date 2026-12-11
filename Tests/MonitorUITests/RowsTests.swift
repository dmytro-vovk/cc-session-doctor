import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

func session(_ pid: Int32, _ status: String, age: Double?, context: Int? = nil, name: String? = nil,
             flags: [String] = []) -> LiveSessionReport {
    var s = liveRow("s\(pid)")
    s.pid = pid
    s.name = name ?? "s\(pid)"
    s.status = status
    s.statusAgeSeconds = age
    s.maxContextTokens = context
    s.flags = flags.map { HealthFlag(kind: $0, detail: "\($0) detail") }
    return s
}

@Suite struct SessionRowsTests {
    @Test func defaultOrderIsWaitingBusyIdleThenLongestFirst() {
        let r = report(live: [session(1, "idle", age: 50), session(2, "busy", age: 10), session(3, "waiting", age: 5),
                              session(4, "idle", age: 500), session(5, "waiting", age: 90)])
        let rows = Rows.sessions(r, now: 1000).sorted(using: SessionRow.defaultOrder)
        #expect(rows.map(\.pid) == [5, 3, 2, 4, 1])
        #expect(rows.first?.id == SessionRow.makeId(pid: 5))
    }

    @Test func missingValuesSortLastInBothDirections() {
        let rows = Rows.sessions(report(live: [session(1, "idle", age: nil, context: 10),
                                               session(2, "idle", age: 5, context: nil),
                                               session(3, "idle", age: 9, context: 20)]), now: 1000)
        let up = rows.sorted(using: [ColumnComparator<SessionRow>(.context)])
        let down = rows.sorted(using: [ColumnComparator<SessionRow>(.context, order: .reverse)])
        #expect(up.map(\.pid) == [1, 3, 2])
        #expect(down.map(\.pid) == [3, 1, 2])
    }

    @Test func displayStringsFilterAndFacts() {
        let s = session(7, "waiting", age: 240, context: 966_000, name: "Box", flags: ["context_bloat"])
        let row = Rows.sessions(report(live: [s]), now: 1060)[0]
        #expect(row.forText == "5m")
        #expect(row.contextText == "966K")
        #expect(row.flagsText == "1")
        #expect(row.matches("966k"))
        #expect(row.matches("box"))
        #expect(!row.matches("nothing"))
        #expect(row.matches(""))
        #expect(row.facts.map(\.label) == ["Status", "Status age", "Max context", "Open tasks", "Flags"])
        #expect(row.actions == [.copy("Copy session id", text: "s7")]) // liveRow has no transcript path
    }

    @Test func revealTranscriptWhenThePathIsKnown() {
        var s = session(8, "idle", age: 1)
        s.transcriptPath = "/t/s8.jsonl"
        let row = Rows.sessions(report(live: [s]), now: 1000)[0]
        #expect(row.actions == [.reveal("Reveal transcript", path: "/t/s8.jsonl"), .copy("Copy session id", text: "s8")])
    }
}

@Suite struct TaskRowsTests {
    @Test func idsAreUniqueAcrossSessionsAndOrderIsStuckRunningUnknown() {
        var a = task("b1", .running); a.sessionId = "A"; a.ageSeconds = 10
        var b = task("b1", .stuck); b.sessionId = "B"; b.ageSeconds = 5
        var c = task("b2", .unknown); c.sessionId = "A"; c.ageSeconds = 50
        var d = task("b3", .running); d.sessionId = "A"; d.ageSeconds = 99
        let rows = Rows.tasks(report(tasks: [a, b, c, d]), now: 1000).sorted(using: TaskRow.defaultOrder)
        #expect(rows.map(\.id) == ["B/b1", "A/b3", "A/b1", "A/b2"])
        #expect(Set(rows.map(\.id)).count == 4)
        #expect(TaskRow.makeId(sessionId: "B", taskId: "b1") == "B/b1")
    }

    @Test func commandFallsBackToToolAndOutputActions() {
        var t = task("b1", .stuck)
        t.label = ""
        t.tool = "Agent"
        t.outputPath = "/tmp/o"
        t.outputIdleSeconds = 120
        let row = Rows.tasks(report(tasks: [t]), now: 1000)[0]
        #expect(row.command == "Agent")
        #expect(row.outputIdleText == "2m")
        #expect(row.actions == [.reveal("Reveal output file", path: "/tmp/o"), .copy("Copy task id", text: "b1")])
        #expect(row.facts.first == Fact(label: "Command", value: "Agent"))
    }
}

func folderEntry(_ name: String, _ state: CwdState, size: Int64, cwd: String? = nil) -> TranscriptFolder {
    TranscriptFolder(name: name, path: "/c/projects/\(name)", cwd: cwd, cwdState: state, isWorktree: false,
                     sessionCount: 2, sizeBytes: size, lastModified: 500)
}

@Suite struct ResumeTests {
    @Test func quotesTheFolderAndNeedsOne() {
        #expect(Resume.command(sessionId: "abc", cwd: "/Users/me/my 'proj'")
                == #"cd '/Users/me/my '\''proj'\''' && claude --resume abc"#)
        #expect(Resume.command(sessionId: "abc", cwd: nil) == nil)
        #expect(Resume.command(sessionId: "abc", cwd: "") == nil)
    }
}

@Suite struct HealthRowsTests {
    @Test func liveFirstThenRecentResumeOnlyForPastSessions() {
        var past = health("P", live: false, last: 50)
        past.transcriptPath = "/t/P.jsonl"
        let rows = Rows.health(report(health: [health("A", live: false, last: 90), past, health("L", live: true, last: 10)]),
                               now: 1000).sorted(using: HealthRow.defaultOrder)
        #expect(rows.map(\.id) == ["L", "A", "P"])
        let p = rows.first { $0.id == "P" }!
        #expect(p.actions == [.reveal("Reveal transcript", path: "/t/P.jsonl"), .copy("Copy session id", text: "P"),
                              .copy("Copy resume command", text: "cd '/r' && claude --resume P")])
        let l = rows.first { $0.id == "L" }!
        #expect(!l.actions.contains { $0.title == "Copy resume command" })
    }

    @Test func duplicateSessionIdsKeepTheFirst() {
        let rows = Rows.health(report(health: [health("A", live: true, last: 9), health("A", live: false, last: 1)]), now: 1000)
        #expect(rows.count == 1)
        #expect(rows[0].live)
    }

    @Test func chipsPerFlagKind() {
        var h = health("A", live: false, last: 1)
        h.flags = [HealthFlag(kind: "context_bloat", detail: "x"), HealthFlag(kind: "long_session", detail: "y")]
        let rows = Rows.health(report(health: [h, health("B", live: false, last: 2)]), now: 1000)
        #expect(Chips.health(rows) == [Chip(id: "all", title: "All", count: 2),
                                       Chip(id: "context_bloat", title: "Context bloat", count: 1),
                                       Chip(id: "long_session", title: "Long session", count: 2)])
        #expect(rows.filter { $0.shown(in: "context_bloat") }.map(\.id) == ["A"])
    }
}

@Suite struct WorktreeRowsTests {
    @Test func largestFirstStatusChipsAndFacts() {
        var broken = worktree("w3", safe: false, size: 50)
        broken.blockers = ["git_error"]
        let rows = Rows.worktrees(report(leftovers: leftovers([worktree("w1", safe: true, size: 10),
                                                              worktree("w2", safe: false, size: 900), broken])))
            .sorted(using: [ColumnComparator<WorktreeRow>(.size, order: .reverse)])
        #expect(rows.map(\.id) == ["/p/w2", "/p/w3", "/p/w1"])
        #expect(rows.map(\.status) == ["unpushed commits", "git error", "safe"])
        #expect(Chips.worktrees(rows) == [Chip(id: "all", title: "All", count: 3), Chip(id: "safe", title: "Safe", count: 1),
                                          Chip(id: "blocked", title: "Blocked", count: 2)])
        #expect(rows.filter { $0.shown(in: "safe") }.map(\.id) == ["/p/w1"])
        let gitError = rows[1]
        #expect(!gitError.facts.contains { $0.label == "Uncommitted" || $0.label == "Branch" })
        #expect(gitError.facts.contains(Fact(label: "Git", value: "git error")))
        #expect(rows[0].actions == [.reveal("Reveal in Finder", path: "/p/w2"), .shell("Open in Terminal", path: "/p/w2"),
                                         .copy("Copy path", text: "/p/w2")])
        #expect(rows[0].matches("unpushed"))
        #expect(Rows.worktrees(report()).isEmpty)
    }

    /// Same merge rules as the MCP server and the Projects page; "Safe" (removal) still goes by the scanner's blockers.
    @Test func mergeStateFromTheInventory() {
        func wt(_ name: String, branch: String, blockers: [String], ahead: Int?) -> WorktreeReport {
            WorktreeReport(path: "/r/.claude/worktrees/\(name)", repo: "/r", branch: branch, headOnBranch: true, dirtyCount: 0,
                           upstream: "o/\(branch)", ahead: ahead, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: 1, ageDays: 1,
                           liveSession: false, blockers: blockers)
        }
        func br(_ name: String, merged: Bool, notIn: Int?) -> BranchInfo {
            BranchInfo(name: name, tip: "abc", upstream: nil, upstreamExists: false, merged: merged, noOwnCommits: false,
                       notInDefault: notIn, checkedOutAt: nil, isDefaultLocal: false, lastCommitAt: nil)
        }
        let ws = [wt("m", branch: "m", blockers: ["unpushed_commits"], ahead: 2),
                  wt("u", branch: "u", blockers: ["submodules_not_checked"], ahead: 0)]
        let inv = ProjectInventory(projects: [Project(id: "/r", kind: .repo, name: "r", path: "/r", worktrees: ws,
                                                      branches: [br("m", merged: true, notIn: nil), br("u", merged: false, notIn: 3)],
                                                      defaultName: "main")], generatedAt: 0)
        let rows = Rows.worktrees(report(leftovers: leftovers(ws)), inventory: inv)
        let m = rows.first { $0.id.hasSuffix("/m") }!, u = rows.first { $0.id.hasSuffix("/u") }!
        #expect(m.status == "merged")
        #expect(!m.isSafe) // removal unchanged
        #expect(!m.facts.contains { $0.label == "Unpushed" })
        #expect(u.status == "submodules not checked")
        #expect(u.facts.contains(Fact(label: "Not in main", value: "3")))
        #expect(u.facts.first { $0.label == "Blockers" }?.value == "submodules not checked\nunmerged commits")
        #expect(Rows.worktrees(report(leftovers: leftovers(ws))).first { $0.id.hasSuffix("/m") }?.status == "unpushed commits")
        // A worktree listed under "No repo" (not_a_worktree) still gets the merge rule, as in the MCP server.
        let stray = wt("s", branch: "s", blockers: ["not_a_worktree"], ahead: 0)
        let noRepo = ProjectInventory(projects: [Project(id: "noRepo", kind: .noRepo, name: "No repo", path: nil, worktrees: [stray])],
                                      generatedAt: 0)
        #expect(Rows.worktrees(report(leftovers: leftovers([stray])), inventory: noRepo)[0].facts
            .first { $0.label == "Blockers" }?.value == "not a worktree\nmerge state unknown")
    }
}

@Suite struct FolderRowsTests {
    @Test func stateColumnChipsAndTitles() {
        let rows = Rows.folders(report(leftovers: leftovers([], folders: [
            folderEntry("-a", .gone, size: 5, cwd: "/Users/me/a"), folderEntry("-b", .undetermined, size: 9),
        ]))).sorted(using: FolderRow.defaultOrder)
        #expect(rows.map(\.title) == ["-b", "/Users/me/a"]) // cwd, else the folder name
        #expect(rows.map(\.state) == ["undetermined", "gone"])
        #expect(Chips.folders(rows) == [Chip(id: "all", title: "All", count: 2), Chip(id: "gone", title: "Gone", count: 1),
                                        Chip(id: "undetermined", title: "Undetermined", count: 1)])
        let onlyGone = Rows.folders(report(leftovers: leftovers([], folders: [folderEntry("-a", .gone, size: 5)])))
        #expect(Chips.folders(onlyGone).map(\.id) == ["all", "gone"])
        #expect(rows[1].actions == [.reveal("Reveal in Finder", path: "/c/projects/-a")])
    }
}

@Suite struct RowsFixTests {
    @Test func resumeQuotesUnsafeSessionIds() {
        #expect(Resume.command(sessionId: "x;touch y", cwd: "/r") == "cd '/r' && claude --resume 'x;touch y'")
        #expect(Resume.command(sessionId: "it's", cwd: "/r") == #"cd '/r' && claude --resume 'it'\''s'"#)
        #expect(Resume.command(sessionId: "0a1b-2c.d_E", cwd: "/r") == "cd '/r' && claude --resume 0a1b-2c.d_E")
    }

    @Test func futureLastActivityNeverShowsNegative() {
        let row = Rows.health(report(health: [health("P", live: false, last: 1030)]), now: 1000)[0]
        #expect(row.lastActivityText == "0s ago")
    }

    @Test func healthRowWithoutFlagsOmitsFlagsFact() {
        let h = SessionHealth(sessionId: "P", cwd: "/r", live: false, lastActivity: 900, activeSeconds: 0,
                              tokens: TokenTotals(), maxContextTokens: 0, compactions: 0, subagentCount: 0, flags: [])
        let row = Rows.health(report(health: [h]), now: 1000)[0]
        #expect(!row.facts.map(\.label).contains("Flags"))
    }

    @Test func liveSessionWithoutCwdFallsBackToHealthCwd() {
        var s = liveRow("S")
        s.cwd = nil
        var h = health("S", live: true, last: 900)
        h.cwd = "/x"
        let row = Rows.sessions(report(live: [s], health: [h]), now: 1000)[0]
        #expect(row.folder == Fmt.path("/x"))
        s.cwd = ""
        #expect(Rows.sessions(report(live: [s], health: [h]), now: 1000)[0].folder == Fmt.path("/x"))
    }

    /// An id starting with "-" would be read by claude as an option, quoted or not.
    @Test func noResumeCommandForAnIdThatLooksLikeAnOption() {
        #expect(Resume.command(sessionId: "--dangerously-skip-permissions", cwd: "/r") == nil)
        #expect(Resume.command(sessionId: "-x", cwd: "/r") == nil)
        #expect(Resume.command(sessionId: "", cwd: "/r") == nil)
    }
}
