import Foundation
import SessionMonitorCore

/// GitHub's colour roles: open (green), done (purple), attention (amber), broken (red), idle (gray).
public enum Tone: Sendable, Equatable { case open, done, attention, broken, idle }

public struct Tag: Equatable, Hashable, Sendable {
    public var text: String
    public var tone: Tone
}

public enum ProjectGroup: String, CaseIterable, Sendable {
    case live, worktrees, branches, transcripts, leftovers, goneFolders, unknownFolders, gone
    public var title: String {
        switch self {
        case .live: "Live"
        case .worktrees: "Worktrees"
        case .branches: "Branches"
        case .transcripts: "Transcripts"
        case .leftovers: "Leftovers of ended sessions"
        case .goneFolders: "Folders of gone worktrees"
        case .unknownFolders: "Folders with unknown cwd"
        case .gone: "Gone folders"
        }
    }
}

public struct ProjectListRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var tone: Tone
    public var systemImage: String
    /// What the icon and its colour mean (its tooltip).
    public var iconHelp: String = ""
}

public struct ProjectItemRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var group: ProjectGroup
    public var systemImage: String
    /// What the icon and its colour mean (its tooltip).
    public var iconHelp: String = ""
    public var tone: Tone
    public var title: String
    public var tags: [Tag] = []
    public var detail: String = ""
    public var indent = false
    public var children: [ProjectItemRow] = []
    public var facts: [Fact] = []
    public var actions: [RowAction] = []
}

public enum ProjectRows {
    /// The collapsed row (and page) of all gone projects.
    public static let goneId = "gone"
    static let transcriptLimit = 20

    /// Sessions a gone project's removable folder rows stand for. A folder that cannot go whole (memory, a
    /// session with an existing or unknown folder) does not cover its sessions: they get transcript rows, so
    /// they can still be removed one by one (spec "Auto-memory").
    static func coveredByFolders(_ p: Project) -> Set<String> {
        Set(p.folders.filter(\.removableWhole).flatMap { $0.sessions.map(\.id) })
    }

    public static func live(_ r: Report?) -> LiveState {
        LiveState(sessionIds: Set(r?.live.map(\.sessionId) ?? []), unknown: r?.stats.sessionsDirError != nil)
    }

    /// The project each live session belongs to, by its live cwd (computed once per list).
    static func liveProjects(_ r: Report?, _ inv: ProjectInventory, resolve: (String) -> String) -> [String: String] {
        Dictionary((r?.live ?? []).map { ($0.sessionId, projectId(ofLive: $0, inv, resolve: resolve)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Waiting sessions count by their live cwd only, so one session counts in one project.
    static func waitingCount(_ p: Project, _ r: Report?, _ liveProject: [String: String]) -> Int {
        r?.needsYou.filter { $0.status == "waiting" && liveProject[$0.sessionId] == p.id }.count ?? 0
    }

    static func needsYou(_ p: Project, _ r: Report?, _ liveProject: [String: String]) -> Bool {
        guard let r else { return false }
        let ids = Set(p.sessions.map(\.id))
        return waitingCount(p, r, liveProject) > 0
            || r.backgroundTasks.contains { $0.state == .stuck && (ids.contains($0.sessionId) || liveProject[$0.sessionId] == p.id) }
    }

    public static func list(_ inv: ProjectInventory, report: Report?, resolve: (String) -> String = { $0 }) -> [ProjectListRow] {
        let live = live(report)
        let liveProject = liveProjects(report, inv, resolve: resolve)
        let liveHere = Set(liveProject.values)
        let real = inv.projects.filter { $0.kind != .gone }.map { current($0, report: report) }
            .filter { p in p.kind != .noRepo || liveHere.contains(p.id) || !p.sessions.isEmpty || !p.worktrees.isEmpty
                || !p.folders.isEmpty || !p.leftovers.isEmpty }
            // Each project's totals once, then sort: in the comparator they cost n log n project walks (this list
            // is rebuilt on every 10 s refresh while Projects is shown).
            .map { p in (p: p, needs: needsYou(p, report, liveProject), removable: p.removableBytes(live), name: p.name.lowercased()) }
            .sorted { a, b in (a.needs ? 0 : 1, -a.removable, a.name) < (b.needs ? 0 : 1, -b.removable, b.name) }
        var rows = real.map { e -> ProjectListRow in
            let p = e.p, removable = e.removable
            let waiting = waitingCount(p, report, liveProject)
            var parts: [String] = []
            if waiting > 0 { parts.append("\(waiting) waiting") }
            parts.append(removable > 0 ? "\(Fmt.bytes(removable)) removable" : "nothing to clean")
            let tone: Tone = e.needs ? .attention : removable > 0 ? .done : .idle
            let what = p.kind == .noRepo ? "Sessions with no git repository found (none, or their folder could not be checked)" : "Git repository"
            let state = e.needs ? "needs you" : removable > 0 ? "has something to clean" : "nothing to clean"
            return ProjectListRow(id: p.id, name: p.name, subtitle: parts.joined(separator: " · "), tone: tone,
                                  systemImage: p.kind == .noRepo ? "questionmark.folder" : "book.closed",
                                  iconHelp: "\(what): \(state)")
        }
        let gone = inv.projects.filter { $0.kind == .gone }
        if !gone.isEmpty {
            let bytes = gone.reduce(Int64(0)) { $0 + $1.removableBytes(live) }
            let waiting = gone.reduce(0) { $0 + waitingCount($1, report, liveProject) }
            rows.append(ProjectListRow(id: goneId, name: "+ \(gone.count) gone folder\(gone.count == 1 ? "" : "s")",
                                       subtitle: (waiting > 0 ? "\(waiting) waiting · " : "") + Fmt.bytes(bytes),
                                       tone: waiting > 0 ? .attention : .broken, systemImage: "book.closed",
                                       iconHelp: "Projects whose folder no longer exists" + (waiting > 0 ? ": a session is waiting" : "")))
        }
        return rows
    }

    /// The stored pick if it is still in the list (a project can vanish between scans), else the first row.
    public static func effectiveId(_ stored: String?, in list: [ProjectListRow]) -> String? {
        if let stored, list.contains(where: { $0.id == stored }) { return stored }
        return list.first?.id
    }

    public static func header(_ id: String, _ inv: ProjectInventory, report: Report?, resolve: (String) -> String = { $0 }) -> (title: String, path: String?, summary: String)? {
        let live = live(report)
        if id == goneId {
            let gone = inv.projects.filter { $0.kind == .gone }
            return ("Gone folders", nil, "\(Fmt.plural(gone.count, "gone folder")) · \(Fmt.bytes(gone.reduce(0) { $0 + $1.removableBytes(live) })) removable")
        }
        guard let p0 = inv.projects.first(where: { $0.id == id }) else { return nil }
        let p = current(p0, report: report)
        return (p.name, p.path, "\(Fmt.bytes(p.removableBytes(live))) removable · \(Fmt.bytes(p.inUseBytes(live))) in use")
    }

    public static func page(_ id: String, _ inv: ProjectInventory, report: Report?, now: Double, resolve: (String) -> String = { $0 }) -> [ProjectItemRow] {
        if id == goneId {
            let live = live(report)
            return inv.projects.filter { $0.kind == .gone }.sorted { $0.name.lowercased() < $1.name.lowercased() }.flatMap { p -> [ProjectItemRow] in
                // Everything the project has: live sessions, its folders, the transcripts no folder row covers, leftovers.
                let inFolders = coveredByFolders(p)
                var rest = p
                rest.sessions = p.sessions.filter { !inFolders.contains($0.id) }
                return liveRows(p, inv, report: report, now: now, resolve: resolve)
                    + p.folders.map { var r = folderRow($0, project: p.id, report: report, now: now); r.group = .gone; return r }
                    + transcriptRows(rest, live: live, now: now)
                    + leftoverRows(p, live: live)
            }
        }
        guard let p0 = inv.projects.first(where: { $0.id == id }) else { return [] }
        let p = current(p0, report: report)
        let live = live(report)
        var rows: [ProjectItemRow] = []
        rows += liveRows(p, inv, report: report, now: now, resolve: resolve)
        rows += p.worktrees.map { worktreeRow($0, project: p.id, branches: AgentViews.branchesKnown(p) ? p.branches : [],
                                               defaultName: p.defaultName) }
        rows += p.branches.map { branchRow($0, project: p.id, defaultName: p.defaultName, now: now) }
        rows += transcriptRows(p, live: live, now: now)
        rows += leftoverRows(p, live: live)
        if p.kind == .repo { rows += p.folders.map { folderRow($0, project: p.id, report: report, now: now) } }
        if p.kind == .noRepo {
            rows += p.folders.map {
                var r = folderRow($0, project: p.id, report: report, now: now)
                r.group = .unknownFolders
                r.iconHelp = r.tone == .done ? "Transcript folder with no git repository found: safe to remove"
                    : "Transcript folder with no git repository found: kept, see its tags"
                return r
            }
        }
        return rows
    }

    // MARK: groups

    /// The project with its worktrees replaced by the current report's (the fast scan relabels them
    /// every 10 s, so `in_use_by_session` / `live_session` show without waiting for the next full scan).
    public static func current(_ p: Project, report: Report?) -> Project {
        guard let now = report?.leftovers?.worktrees else { return p }
        var p = p
        let byPath = Dictionary(now.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        p.worktrees = Leftovers.ordered(p.worktrees.map { byPath[$0.path] ?? $0 }) // a relabel can change safe/blocked
        return p
    }

    /// Spec: a live session belongs to the project of its cwd. The cwd is resolved (project paths are
    /// realpaths), then the repo or gone project whose path is the longest prefix wins (nested repos go to
    /// the inner one, worktrees under `.claude/worktrees` to their repo); else "No repo".
    static func projectId(ofLive s: LiveSessionReport, _ inv: ProjectInventory,
                          resolve: (String) -> String = { $0 }) -> String {
        guard let cwd = s.cwd else { return ProjectKey.noRepo.id }
        let c = resolve(cwd) + "/"
        let owner = inv.projects.filter { $0.kind != .noRepo }.filter { p in p.path.map { c.hasPrefix($0 + "/") } ?? false }
            .max { ($0.path?.count ?? 0) < ($1.path?.count ?? 0) }
        return owner?.id ?? ProjectKey.noRepo.id
    }

    static func liveRows(_ p: Project, _ inv: ProjectInventory, report: Report?, now: Double, resolve: (String) -> String = { $0 }) -> [ProjectItemRow] {
        guard let r = report else { return [] }
        let sessions = r.live.filter { projectId(ofLive: $0, inv, resolve: resolve) == p.id }
        return sessions.map { s in
            let (tone, image, help): (Tone, String, String) = switch s.status {
            case "waiting": (.attention, "exclamationmark.bubble", "Live session waiting for you")
            case "busy": (.open, "circle.dotted", "Live session working")
            default: (.idle, "pause.circle", "Live session idle")
            }
            var children: [ProjectItemRow] = []
            if let c = s.cwd, c.contains("/.claude/worktrees/") {
                children.append(ProjectItemRow(id: "\(p.id)|livewt:\(s.pid)", group: .live, systemImage: "arrow.triangle.branch",
                                               iconHelp: "The worktree this session works in",
                                               tone: .open, title: Fmt.path(c), indent: true))
            }
            for t in r.backgroundTasks where t.sessionId == s.sessionId {
                let tt: Tone = t.state == .stuck ? .broken : t.state == .running ? .open : .idle
                children.append(ProjectItemRow(id: "\(p.id)|task:\(s.sessionId)/\(t.id)", group: .live,
                                               systemImage: t.state == .stuck ? "xmark.circle" : "terminal",
                                               iconHelp: t.state == .stuck ? "Background task stuck: no output for a long time"
                                                   : t.state == .running ? "Background task running" : "Background task",
                                               tone: tt,
                                               title: t.label.isEmpty ? t.tool : t.label,
                                               tags: [Tag(text: "\(t.state.rawValue) \(Fmt.duration(t.ageSeconds))", tone: tt)],
                                               detail: t.outputIdleSeconds.map { "output idle \(Fmt.duration($0))" } ?? "", indent: true))
            }
            let status = s.status ?? "unknown"
            return ProjectItemRow(id: "\(p.id)|live:\(s.pid)", group: .live, systemImage: image, iconHelp: help, tone: tone,
                                  title: s.name ?? String(s.sessionId.prefix(8)),
                                  tags: [Tag(text: "\(status) \(Fmt.duration(s.statusAgeSeconds))", tone: tone)],
                                  detail: Fmt.path(s.cwd), children: children,
                                  facts: facts([("Session", s.sessionId), ("Folder", s.cwd), ("Status", status)]),
                                  actions: s.cwd.map { [.reveal("Reveal in Finder", path: $0), .copy("Copy path", text: $0)] } ?? [])
        }
    }

    static func worktreeRow(_ w: WorktreeReport, project: String, branches: [BranchInfo]? = nil, defaultName: String? = nil) -> ProjectItemRow {
        // Same merge rules as the MCP server; nil branches = not given (tests, callers without a project): raw blockers.
        let effective = branches.map { AgentViews.worktreeBlockers(w, branches: $0, branchesKnown: !$0.isEmpty) }
        let b = Set(effective?.blockers ?? w.blockers)
        let droppedUnpushed = w.blockers.contains("unpushed_commits") && !b.contains("unpushed_commits")
        let inUse = !b.intersection(["live_session", "in_use_by_session", "recently_active"]).isEmpty
        let broken = !b.intersection(["head_not_on_any_branch", "git_error"]).isEmpty
        let tone: Tone = w.safeToRemove ? .done : broken ? .broken : inUse ? .open : .attention
        let image: String = w.safeToRemove ? "arrow.triangle.merge"
            : inUse ? "arrow.triangle.branch"
            : b.contains("uncommitted_changes") ? "doc.badge.ellipsis"
            : b.contains("unpushed_commits") ? "arrow.up.circle"
            : b.contains("unmerged_commits") ? "arrow.triangle.pull"
            : broken ? "xmark.circle" : "exclamationmark.triangle"
        let bySession = !b.intersection(["live_session", "in_use_by_session"]).isEmpty
        let help: String = w.safeToRemove ? "Worktree safe to remove: clean, nothing unpushed, not in use"
            : inUse ? (bySession ? "Worktree in use by a session" : "Worktree kept: recently active")
            : b.contains("uncommitted_changes") ? "Worktree kept: it has uncommitted changes"
            : b.contains("unpushed_commits") ? "Worktree kept: it has unpushed commits"
            : b.contains("unmerged_commits") ? "Worktree kept: its branch has commits not in the default branch"
            : broken ? "Worktree kept: detached HEAD or a git error"
            : "Worktree kept: see its tags for why"
        var tags: [Tag] = []
        if w.safeToRemove { tags.append(Tag(text: "safe", tone: .done)) }
        if w.dirtyCount > 0 { tags.append(Tag(text: "\(w.dirtyCount) uncommitted", tone: .attention)) }
        if b.contains("unpushed_commits") {
            if let a = w.ahead, a > 0 { tags.append(Tag(text: "\(a) unpushed", tone: .attention)) }
            else { tags.append(Tag(text: "unpushed", tone: .attention)) } // count unknown
        } else if droppedUnpushed { tags.append(Tag(text: "merged", tone: .done)) } // its commits are in the default branch
        if b.contains("unmerged_commits"), let n = effective?.unmerged {
            tags.append(Tag(text: "\(n) not " + (defaultName.map { "in \($0)" } ?? "merged"), tone: .attention))
        }
        if b.contains("merge_state_unknown") { tags.append(Tag(text: "merge unknown", tone: .attention)) }
        if b.contains("not_a_worktree") { tags.append(Tag(text: "not a worktree", tone: .attention)) }
        for s in w.secretLikeIgnored.prefix(2) { tags.append(Tag(text: (s as NSString).lastPathComponent, tone: .attention)) }
        for x in ["live_session": "live session", "in_use_by_session": "in use (subagent)", "recently_active": "recently active",
                  "locked": "locked", "head_not_on_any_branch": "detached HEAD", "git_error": "git error",
                  "live_sessions_unknown": "sessions unknown", "submodules_not_checked": "submodules"]
            .sorted(by: { $0.key < $1.key }) where b.contains(x.key) {
            tags.append(Tag(text: x.value, tone: x.key == "live_session" || x.key == "in_use_by_session" || x.key == "recently_active" ? .open
                             : x.key == "head_not_on_any_branch" || x.key == "git_error" ? .broken : .attention))
        }
        let name = (w.path as NSString).lastPathComponent
        return ProjectItemRow(id: "\(project)|worktree:\(w.path)", group: .worktrees, systemImage: image, iconHelp: help, tone: tone,
                              title: name, tags: tags,
                              detail: "\(w.sizeBytes.map(Fmt.bytes) ?? "?") · \(w.ageDays)d",
                              facts: facts([("Path", w.path), ("Branch", w.branch ?? "detached"),
                                                      ("Blockers", w.blockers.isEmpty ? "none" : w.blockers.joined(separator: "\n"))]),
                              actions: [.reveal("Reveal in Finder", path: w.path), .copy("Copy path", text: w.path)])
    }

    static func branchRow(_ b: BranchInfo, project: String, defaultName: String? = nil, now: Double) -> ProjectItemRow {
        let (tone, image, tags): (Tone, String, [Tag])
        let help: String
        if b.isDefaultLocal {
            (tone, image, tags) = (.idle, "arrow.triangle.branch", [Tag(text: "default", tone: .idle)])
            help = "The default branch"
        } else if let at = b.checkedOutAt {
            (tone, image, tags) = (.open, "arrow.triangle.branch", [Tag(text: "checked out in \((at as NSString).lastPathComponent)", tone: .open)])
            help = "Branch checked out in a worktree"
        } else if b.merged && b.noOwnCommits {
            (tone, image, tags) = (.idle, "arrow.triangle.branch", [Tag(text: "no own commits", tone: .idle)])
            help = "Branch that never moved since it was made"
        } else if b.merged {
            help = "Branch merged into the default branch"
            var t = [Tag(text: "merged", tone: .done)]
            if b.upstreamExists, let u = b.upstream { t.append(Tag(text: "tracks \(u.replacingOccurrences(of: "refs/remotes/", with: ""))", tone: .idle)) }
            (tone, image, tags) = (.done, "arrow.triangle.merge", t)
        } else {
            let n = b.notInDefault.map { "\($0) not " + (defaultName.map { "in \($0)" } ?? "merged") } ?? "not merged"
            (tone, image, tags) = (.attention, "arrow.triangle.pull", [Tag(text: n, tone: .attention)])
            help = "Branch with commits that are not in the default branch"
        }
        return ProjectItemRow(id: "\(project)|branch:\(b.name)", group: .branches, systemImage: image, iconHelp: help, tone: tone,
                              title: b.name, tags: tags,
                              detail: b.lastCommitAt.map { "\(Fmt.duration(now - $0)) ago" } ?? "",
                              facts: facts([("Branch", b.name), ("Tip", String(b.tip.prefix(10))), ("Upstream", b.upstream)]),
                              actions: [.copy("Copy name", text: b.name)])
    }

    static func transcriptRows(_ p: Project, live: LiveState, now: Double) -> [ProjectItemRow] {
        func row(_ s: ProjectSession) -> ProjectItemRow {
            let inUse = live.inUse(s.id)
            let tone: Tone = live.sessionIds.contains(s.id) ? .open : inUse ? .idle : .done
            var tags: [Tag] = []
            if live.sessionIds.contains(s.id) { tags.append(Tag(text: "live", tone: .open)) }
            else if live.unknown { tags.append(Tag(text: "sessions unknown", tone: .idle)) }
            if let n = s.subagentCount, n > 0 { tags.append(Tag(text: Fmt.plural(n, "subagent"), tone: .idle)) }
            if let w = s.worktree { tags.append(Tag(text: (w as NSString).lastPathComponent, tone: .idle)) }
            if s.cwd == nil || s.cwdState == .undetermined { tags.append(Tag(text: "unknown folder", tone: .idle)) }
            for f in s.flags { tags.append(Tag(text: f.kind.replacingOccurrences(of: "_", with: " "), tone: .attention)) }
            let ended = s.lastActivity.map { "\(Fmt.duration(now - $0)) ago" } ?? "?"
            return ProjectItemRow(id: "\(p.id)|session:\(s.id)", group: .transcripts,
                                  systemImage: tone == .open ? "circle.dotted" : "checkmark.circle",
                                  iconHelp: tone == .open ? "Transcript of a live session"
                                      : live.unknown ? "Transcript kept: live sessions could not be read, so it may still be in use"
                                      : inUse ? "Transcript of an ended session still used by a live one (subagent)"
                                      : "Transcript of an ended session", tone: tone,
                                  title: s.title ?? "\(s.id.prefix(8))", tags: tags, detail: "\(Fmt.bytes(s.bytes)) · \(ended)",
                                  facts: facts([("Session", s.id), ("Folder", s.cwd), ("Files", s.paths.joined(separator: "\n"))]),
                                  actions: s.paths.first.map { [.reveal("Reveal in Finder", path: $0), .copy("Copy path", text: $0)] } ?? [])
        }
        // Live transcripts always show; only ended ones fold, past 20.
        let liveOnes = p.sessions.filter { live.sessionIds.contains($0.id) }
        let ended = p.sessions.filter { !live.sessionIds.contains($0.id) }
        guard ended.count > transcriptLimit else { return (liveOnes + ended).map(row) }
        let shown = ended.prefix(transcriptLimit), rest = ended.dropFirst(transcriptLimit)
        let bytes = rest.reduce(Int64(0)) { $0 + $1.bytes }
        return (liveOnes + shown).map(row) + [ProjectItemRow(id: "\(p.id)|session-more", group: .transcripts, systemImage: "ellipsis.circle",
                                                iconHelp: "Older ended sessions, folded", tone: .done, title: "+ \(rest.count) more ended", detail: Fmt.bytes(bytes),
                                                children: rest.map { var r = row($0); r.indent = true; return r })]
    }

    static func leftoverRows(_ p: Project, live: LiveState) -> [ProjectItemRow] {
        let kinds: [(SessionLeftover.Kind, String, String, String)] = [
            (.fileHistory, "File history", "clock.arrow.circlepath", "File history: copies Claude kept of the files it edited"),
            (.taskOutput, "Task output", "terminal", "Output files of background tasks"),
            (.sessionEnv, "Session folders", "folder", "Per-session folders Claude Code left behind"),
        ]
        return kinds.compactMap { kind, title, image, help in
            let items = p.leftovers.filter { $0.kind == kind && !live.inUse($0.sessionId) }
            guard !items.isEmpty else { return nil }
            let bytes = items.reduce(Int64(0)) { $0 + $1.bytes }
            var tags: [Tag] = []
            if kind == .fileHistory { tags.append(Tag(text: "file copies", tone: .attention)) }
            let ids = Set(p.sessions.map(\.id))
            let children = items.map { l in
                let orphan = !ids.contains(l.sessionId) // no transcript for this session anywhere
                return ProjectItemRow(id: "\(p.id)|leftover:\(kind.rawValue):\(l.path)", group: .leftovers, systemImage: image,
                               iconHelp: orphan ? help + ", of a session with no transcript" : help,
                               tone: orphan ? .idle : .done, title: String(l.sessionId.prefix(8)),
                               tags: orphan ? [Tag(text: "no session", tone: .idle)] : [], detail: Fmt.bytes(l.bytes), indent: true,
                               facts: facts([("Path", l.path)]),
                               actions: [.reveal("Reveal in Finder", path: l.path), .copy("Copy path", text: l.path)])
            }
            return ProjectItemRow(id: "\(p.id)|leftovers:\(kind.rawValue)", group: .leftovers, systemImage: image, iconHelp: help, tone: .done,
                                  title: "\(title) of \(Fmt.plural(items.count, "session"))", tags: tags,
                                  detail: Fmt.bytes(bytes), children: children)
        }
    }

    static func folderRow(_ f: FolderInventory, project: String, report: Report?, now: Double) -> ProjectItemRow {
        let live = live(report)
        let inUse = f.sessions.contains { live.inUse($0.id) }
        let ok = f.removableWhole && !inUse
        var tags: [Tag] = [] // most important first: narrow rows keep only the leading tags
        if f.hasMemory { tags.append(Tag(text: "memory, kept", tone: .attention)) }
        let existing = f.sessions.filter { $0.cwdState == .exists }.count
        if existing > 0 { tags.append(Tag(text: "\(existing) with existing folder", tone: .attention)) }
        if f.sessions.contains(where: { $0.cwd == nil || $0.cwdState == .undetermined }) { tags.append(Tag(text: "unknown folder", tone: .idle)) }
        tags.append(Tag(text: Fmt.plural(f.sessions.count, "session"), tone: .idle))
        let newest = f.sessions.max { ($0.lastModified ?? 0) < ($1.lastModified ?? 0) } // as ProjectBuilder picks the folder's project
        let age = f.sessions.compactMap(\.lastModified).max().map { "\(Fmt.duration(now - $0)) ago" } ?? "?"
        return ProjectItemRow(id: "\(project)|folder:\(f.path)", group: .goneFolders, systemImage: "folder.badge.minus",
                              iconHelp: ok ? "Transcript folder of a project folder that is gone: safe to remove"
                                  : "Transcript folder of a project folder that is gone: kept, see its tags",
                              tone: ok ? .done : .attention, title: newest?.cwd.map { ($0 as NSString).lastPathComponent } ?? f.name,
                              tags: tags, detail: "\(Fmt.bytes(f.sizeBytes)) · \(age)",
                              facts: facts([("Folder", f.path), ("Recorded folder", newest?.cwd)]),
                              actions: [.reveal("Reveal in Finder", path: f.path), .copy("Copy path", text: f.path)])
    }

    /// The project id a row id belongs to (`<project>|<row>`).
    public static func project(ofRow id: String) -> String? {
        id.split(separator: "|", maxSplits: 1).first.map(String.init)
    }

    /// A row (or a child row) by id.
    public static func find(_ id: String, _ inv: ProjectInventory, report: Report?, now: Double, resolve: (String) -> String = { $0 }) -> ProjectItemRow? {
        guard var p = project(ofRow: id) else { return nil }
        if p.hasPrefix("gone:") { p = goneId } // gone projects share one page
        for r in page(p, inv, report: report, now: now, resolve: resolve) {
            if r.id == id { return r }
            if let c = r.children.first(where: { $0.id == id }) { return c }
        }
        return nil
    }
}
