import Foundation

/// Pure views over a scan for the MCP server: abandoned sessions, worktrees at risk, summaries.
/// Output is metadata only: never transcript text or transcript paths (a stuck task's label aside).
public enum AgentViews {
    public struct Context: Sendable {
        public var report: Report
        public var inventory: ProjectInventory
        public var now: Double
        public init(report: Report, inventory: ProjectInventory, now: Double) {
            self.report = report; self.inventory = inventory; self.now = now
        }
    }

    public struct ViewError: Error, Equatable {
        public var message: String
        public init(message: String) { self.message = message }
        init(_ m: String) { message = m }
    }

    // MARK: Rules

    /// merge_state_unknown stays here: without it nothing else may show local-only commits (no upstream).
    static let workBlockers: Set<String> = ["uncommitted_changes", "head_not_on_any_branch", "unpushed_commits",
        "unmerged_commits", "merge_state_unknown", "secret_like_ignored_files", "git_error", "not_a_worktree"]

    /// A check that could not run: nothing was found, but nothing was confirmed either.
    static let unverifiedBlockers: Set<String> = ["submodules_not_checked"]

    /// work_at_risk (work found) > in_use > unverified (a check could not run) > safe.
    static func risk(_ b: [String]) -> String {
        if b.contains(where: workBlockers.contains) { return "work_at_risk" }
        if b.contains(where: { !unverifiedBlockers.contains($0) }) { return "in_use" }
        return b.isEmpty ? "safe" : "unverified"
    }

    /// Existing blockers plus unmerged_commits / merge_state_unknown (spec "Unmerged"). A branch already in the
    /// default branch drops unpushed_commits: its commits cannot be lost, even when its upstream is gone or behind.
    /// Not the default branch itself, which is trivially "merged" when the default ref is the local fallback.
    public static func worktreeBlockers(_ w: WorktreeReport, branches: [BranchInfo], branchesKnown: Bool) -> (blockers: [String], unmerged: Int?) {
        var b = w.blockers
        guard let name = w.branch else { return (b, nil) } // detached: head_not_on_any_branch covers it
        guard branchesKnown, let info = branches.first(where: { $0.name == name }) else {
            b.append("merge_state_unknown"); return (b, nil)
        }
        if info.merged { return (info.isDefaultLocal ? b : b.filter { $0 != "unpushed_commits" }, 0) }
        guard let n = info.notInDefault else { b.append("merge_state_unknown"); return (b, nil) }
        if n > 0 { b.append("unmerged_commits") }
        return (b, n)
    }

    // MARK: Shared helpers

    private static func res(_ p: String) -> String { WorktreeInspector.resolved(p) }
    private static func iso(_ t: Double?) -> JSON { t.map { JSON.string(ISOTime.format($0)) } ?? .null }
    private static func strings(_ a: [String]) -> JSON { .array(a.map(JSON.string)) }

    private static func liveIds(_ c: Context) -> Set<String> { Set(c.report.live.map(\.sessionId)) }
    private static func liveKnown(_ c: Context) -> Bool { c.report.stats.sessionsDirError == nil }

    private static func envelope(_ c: Context) -> [String: JSON] {
        ["schemaVersion": .number(1), "generatedAt": .string(ISOTime.format(c.now)),
         "liveSessionsKnown": .bool(liveKnown(c))]
    }

    private static func select(_ c: Context, _ f: String?) throws -> [Project] {
        guard let f else { return c.inventory.projects }
        // `resolved("")` is the current directory: never a match.
        if f.isEmpty { throw ViewError("project must not be empty") }
        let want = res(f)
        let m = c.inventory.projects.filter {
            $0.name.lowercased() == f.lowercased() || $0.path.map(res) == want
        }
        if m.isEmpty { throw ViewError("no project matches \"\(f)\"") }
        return m
    }

    private static func known(_ p: Project) -> Bool { branchesKnown(p) }
    /// The branch list can be trusted for merge state (the scan ran and found branches).
    public static func branchesKnown(_ p: Project) -> Bool { !p.branchesFailed && !p.branches.isEmpty }

    /// Newest first (nil last), ties by smaller id.
    private static func newestFirst(_ s: [ProjectSession]) -> [ProjectSession] {
        s.sorted { (a, b) in
            let (x, y) = (a.lastActivity ?? -.infinity, b.lastActivity ?? -.infinity)
            return x != y ? x > y : a.id < b.id
        }
    }

    /// Worktrees and the sessions recorded in them, by resolved path, across all projects: a worktree
    /// listed under "No repo" (`not_a_worktree`) keeps the sessions filed under its repo. Each path is
    /// resolved once per call.
    private struct Index {
        var worktrees: [String: (w: WorktreeReport, p: Project)] = [:]
        var sessions: [String: [ProjectSession]] = [:]
        var sessionWT: [String: String] = [:] // session id → resolved worktree path
        /// Resolved cwds of live sessions.
        var liveCwds: [String] = []
        /// Raw path → resolved, so each distinct path is resolved once.
        private var resolvedPaths: [String: String] = [:]

        /// Resolved `p`, from the memo when this index saw it.
        func key(_ p: String) -> String { resolvedPaths[p] ?? res(p) }

        private mutating func memo(_ p: String) -> String {
            if let r = resolvedPaths[p] { return r }
            let r = res(p); resolvedPaths[p] = r; return r
        }

        init(_ inv: ProjectInventory, live: [LiveSessionReport]) {
            for p in inv.projects {
                for w in p.worktrees { worktrees[memo(w.path)] = (w, p) }
                for s in p.sessions {
                    guard let raw = s.worktree else { continue }
                    let wt = memo(raw)
                    sessions[wt, default: []].append(s)
                    sessionWT[s.id] = wt
                }
            }
            for (k, v) in sessions { sessions[k] = newestFirst(v) }
            liveCwds = live.compactMap(\.cwd).filter { !$0.isEmpty }.map { memo($0) } // "" would resolve to our own cwd
        }
    }

    // MARK: Session records

    private struct SessionRec {
        var json: [String: JSON]
        var reasons: [String]
        var idle: Double?
        var live: Bool
        var lastActivity: Double?
    }

    private static func sessionRecord(_ c: Context, _ ix: Index, project p: Project?, session s: ProjectSession?,
                                      live lr: LiveSessionReport?, idleHours: Double) -> SessionRec {
        let isLive = lr != nil
        let idle: Double? = isLive ? lr?.statusAgeSeconds : s?.lastActivity.map { max(0, c.now - $0) }
        let last = s?.lastActivity ?? lr?.lastActivity
        let id = s?.id ?? lr?.sessionId ?? ""
        let stuck = isLive ? c.report.backgroundTasks.filter { $0.sessionId == id && $0.state == .stuck } : []
        let wt = s.flatMap { ix.sessionWT[$0.id] }
        let entry = wt.flatMap { ix.worktrees[$0] }
        let w = entry?.w
        var blockers: [String] = []
        if let entry { blockers = worktreeBlockers(entry.w, branches: entry.p.branches, branchesKnown: known(entry.p)).blockers }
        let wRisk = w == nil ? nil : risk(blockers)

        var reasons: [String] = []
        if let lr {
            if ["idle", "waiting"].contains(lr.status ?? ""), let age = lr.statusAgeSeconds, age > idleHours * 3600 {
                reasons.append("live_idle")
            }
            if !stuck.isEmpty { reasons.append("stuck_background_task") }
        } else if liveKnown(c), let wt, w != nil, let s, let wRisk, ix.sessions[wt]?.first?.id == s.id {
            let occupied = ix.liveCwds.contains { $0 == wt || $0.hasPrefix(wt + "/") }
            if !occupied { reasons.append(wRisk == "work_at_risk" ? "ended_work_left" : "ended_worktree_left") }
        }

        let j: [String: JSON] = [
            "sessionId": .string(id), "title": JSON(s?.title), "name": JSON(lr?.name), "project": JSON(p?.name),
            "projectPath": JSON(p?.path), "cwd": JSON(s?.cwd ?? lr?.cwd), "worktree": JSON(w?.path ?? s?.worktree),
            "live": .bool(isLive), "status": JSON(lr?.status), "lastActivity": iso(last), "idleSeconds": JSON(idle),
            "reasons": strings(reasons), "worktreeRisk": JSON(wRisk),
            "worktreeBlockers": strings(WorktreeSafety.ordered(blockers)),
            "stuckTasks": .array(stuck.map { t in
                // No `label`: it is the command line, which can hold secrets.
                .object(["id": .string(t.id), "tool": .string(t.tool),
                         "ageSeconds": JSON(t.ageSeconds), "outputIdleSeconds": JSON(t.outputIdleSeconds)])
            }),
        ]
        return SessionRec(json: j, reasons: reasons, idle: idle, live: isLive, lastActivity: last)
    }

    /// Records for the sessions of `projects`; with `liveOnly`, also live sessions that have no transcript row.
    private static func records(_ c: Context, _ ix: Index, projects: [Project], liveOnly: Bool, idleHours: Double) -> [SessionRec] {
        let live = Dictionary(c.report.live.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        var out = projects.flatMap { p in
            p.sessions.map { sessionRecord(c, ix, project: p, session: $0, live: live[$0.id], idleHours: idleHours) }
        }
        if liveOnly {
            let rows = Set(c.inventory.projects.flatMap { $0.sessions.map(\.id) })
            out += c.report.live.filter { !rows.contains($0.sessionId) }
                .map { sessionRecord(c, ix, project: nil, session: nil, live: $0, idleHours: idleHours) }
        }
        return out
    }

    private static func abandonedRecords(_ c: Context, _ ix: Index, projects: [Project], liveOnly: Bool, idleHours: Double,
                                         days: Double?) -> [SessionRec] {
        var r = records(c, ix, projects: projects, liveOnly: liveOnly, idleHours: idleHours).filter { !$0.reasons.isEmpty }
        if let days {
            let cutoff = c.now - days * 86400
            // A live session without a transcript row has no last activity: when idle or waiting, its status
            // age stands in for it; otherwise (busy, or no age) it is kept, as unknown is not old. An ended
            // session with unknown activity is dropped.
            r = r.filter { rec in
                let inactive = ["idle", "waiting"].contains(rec.json["status"]?.stringValue ?? "")
                let last = rec.lastActivity ?? (rec.live && inactive ? rec.idle.map { c.now - $0 } : nil)
                return last.map { $0 >= cutoff } ?? rec.live
            }
        }
        return r
    }

    public static func abandonedSessions(_ c: Context, project: String?, idleHours: Double, days: Double?) throws -> JSON {
        let ps = try select(c, project)
        let r = abandonedRecords(c, Index(c.inventory, live: c.report.live), projects: ps, liveOnly: project == nil, idleHours: idleHours, days: days)
        let sorted = r.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            let (wx, wy) = (x.reasons.contains("ended_work_left"), y.reasons.contains("ended_work_left"))
            if wx != wy { return wx }
            let (ix, iy) = (x.idle ?? -.infinity, y.idle ?? -.infinity)
            if ix != iy { return ix > iy }
            return (x.json["sessionId"]?.stringValue ?? "") < (y.json["sessionId"]?.stringValue ?? "")
        }.map(\.element)
        return .object(envelope(c).merging(["sessions": .array(sorted.map { .object($0.json) })]) { $1 })
    }

    // MARK: Worktrees

    private static func rank(_ r: String) -> Int { ["work_at_risk": 0, "in_use": 1, "unverified": 2][r] ?? 3 }

    private static func worktreeRecord(_ w: WorktreeReport, in p: Project, _ ix: Index) -> (json: [String: JSON], risk: String, last: Double?) {
        let (blockers, unmerged) = worktreeBlockers(w, branches: p.branches, branchesKnown: known(p))
        let ss = ix.sessions[ix.key(w.path)] ?? []
        let r = risk(blockers)
        let last = ss.first?.lastActivity
        let j: [String: JSON] = [
            "path": .string(w.path), "repo": .string(w.repo), "project": .string(p.name), "branch": JSON(w.branch),
            "risk": .string(r), "blockers": strings(WorktreeSafety.ordered(blockers)), "dirtyCount": JSON(w.dirtyCount),
            "upstream": JSON(w.upstream), "ahead": JSON(w.ahead), "unmergedCommits": JSON(unmerged),
            "secretLikeIgnored": strings(w.secretLikeIgnored), "liveSession": .bool(w.liveSession),
            "lastSessionId": JSON(ss.first?.id), "lastSessionActivity": iso(last), "sessionCount": JSON(ss.count),
            "ageDays": JSON(w.ageDays), "sizeBytes": JSON(w.sizeBytes),
        ]
        return (j, r, last)
    }

    public static func worktreesAtRisk(_ c: Context, project: String?, includeSafe: Bool) throws -> JSON {
        let ix = Index(c.inventory, live: c.report.live)
        let recs = try select(c, project).flatMap { p in p.worktrees.map { worktreeRecord($0, in: p, ix) } }
            .filter { includeSafe || $0.risk != "safe" }
            .sorted { a, b in
                if rank(a.risk) != rank(b.risk) { return rank(a.risk) < rank(b.risk) }
                let (x, y) = (a.last ?? -.infinity, b.last ?? -.infinity)
                if x != y { return x < y }
                return (a.json["path"]?.stringValue ?? "") < (b.json["path"]?.stringValue ?? "")
            }
        return .object(envelope(c).merging(["worktrees": .array(recs.map { .object($0.json) })]) { $1 })
    }

    // MARK: Summary

    public static func projectSummary(_ c: Context, project: String?) throws -> JSON {
        let ids = liveIds(c)
        let state = LiveState(sessionIds: ids, unknown: !liveKnown(c))
        var rows: [(score: Int, name: String, json: JSON)] = []
        let ix = Index(c.inventory, live: c.report.live)
        for p in try select(c, project) {
            guard !p.sessions.isEmpty || !p.worktrees.isEmpty || !p.branches.isEmpty else { continue }
            let risks = p.worktrees.map { risk(worktreeBlockers($0, branches: p.branches, branchesKnown: known(p)).blockers) }
            let abandoned = abandonedRecords(c, ix, projects: [p], liveOnly: false, idleHours: 24, days: nil).count
            let atRisk = risks.filter { $0 == "work_at_risk" }.count
            let kind = switch p.kind { case .repo: "repo"; case .gone: "gone"; case .noRepo: "no_repo" }
            rows.append((atRisk + abandoned, p.name, .object([
                "name": .string(p.name), "path": JSON(p.path), "kind": .string(kind),
                "liveSessions": JSON(p.sessions.filter { ids.contains($0.id) }.count),
                "abandonedSessions": JSON(abandoned),
                "worktrees": .object(["total": JSON(risks.count), "workAtRisk": JSON(atRisk),
                                      "inUse": JSON(risks.filter { $0 == "in_use" }.count),
                                      "unverified": JSON(risks.filter { $0 == "unverified" }.count),
                                      "safe": JSON(risks.filter { $0 == "safe" }.count)]),
                "unmergedBranches": JSON(p.branches.filter { !$0.merged && !$0.isDefaultLocal }.count),
                "removableBytes": JSON(p.removableBytes(state)),
            ])))
        }
        rows.sort { $0.score != $1.score ? $0.score > $1.score : $0.name < $1.name }
        return .object(envelope(c).merging(["projects": .array(rows.map(\.json))]) { $1 })
    }

    // MARK: get_item

    public static func getItem(_ c: Context, sessionId: String?, worktreePath: String?) throws -> JSON {
        switch (sessionId, worktreePath) {
        case (let id?, nil): return try sessionItem(c, id)
        case (nil, let path?): return try worktreeItem(c, path)
        default: throw ViewError("pass exactly one of session_id or worktree_path")
        }
    }

    private static func sessionItem(_ c: Context, _ query: String) throws -> JSON {
        let rows = c.inventory.projects.flatMap { p in p.sessions.map { (p, $0) } }
        let all = Set(rows.map(\.1.id)).union(c.report.live.map(\.sessionId))
        var id = all.contains(query) ? query : nil
        if id == nil, query.count >= 8 {
            let m = all.filter { $0.hasPrefix(query) }
            if m.count > 1 { throw ViewError("session id prefix is ambiguous") }
            id = m.first
        }
        guard let id else { throw ViewError("no session \"\(query)\"") }
        let row = rows.first { $0.1.id == id }
        let lr = c.report.live.first { $0.sessionId == id }
        var item = sessionRecord(c, Index(c.inventory, live: c.report.live), project: row?.0, session: row?.1, live: lr, idleHours: 24).json
        let flags = row?.1.flags ?? lr?.flags ?? []
        item["flags"] = .array(flags.map { .object(["kind": .string($0.kind), "detail": .string($0.detail)]) })
        item["subagentCount"] = JSON(row?.1.subagentCount)
        item["bytes"] = JSON(row?.1.bytes)
        item["inWindow"] = row.map { .bool($0.1.inWindow) } ?? .null
        return .object(envelope(c).merging(["kind": .string("session"), "item": .object(item)]) { $1 })
    }

    private static func worktreeItem(_ c: Context, _ path: String) throws -> JSON {
        let ix = Index(c.inventory, live: c.report.live)
        if !path.isEmpty, let (w, p) = ix.worktrees[ix.key(path)] {
            let live = liveIds(c)
            var item = worktreeRecord(w, in: p, ix).json
            item["sessions"] = .array((ix.sessions[ix.key(w.path)] ?? []).map {
                .object(["sessionId": .string($0.id), "title": JSON($0.title), "live": .bool(live.contains($0.id)),
                         "lastActivity": iso($0.lastActivity)])
            })
            return .object(envelope(c).merging(["kind": .string("worktree"), "item": .object(item)]) { $1 })
        }
        throw ViewError("no worktree \"\(path)\"")
    }
}
