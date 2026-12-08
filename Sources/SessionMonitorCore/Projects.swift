import Foundation

public enum ProjectKey: Hashable, Sendable {
    case repo(String)
    case gone(String)
    case noRepo

    public var id: String {
        switch self {
        case .repo(let p): "repo:\(p)"
        case .gone(let p): "gone:\(p)"
        case .noRepo: "norepo"
        }
    }
}

public enum ProjectAssigner {
    /// Directories with a `.git` folder among the children of `projectsDir` and one level below
    /// (the levels the worktree scan visits), resolved.
    public static func repos(projectsDir: URL) -> [String] {
        let level1 = SessionFiles.children(projectsDir.path).map(\.1).filter(SessionFiles.isDirectory)
        let level2 = level1.flatMap { SessionFiles.children($0).map(\.1).filter(SessionFiles.isDirectory) }
        return (level1 + level2).filter(hasGitFolder).map(WorktreeInspector.resolved).sorted()
    }

    static func hasGitFolder(_ dir: String) -> Bool {
        SessionFiles.isDirectory((dir as NSString).appendingPathComponent(".git"))
    }

    /// Spec "Assigning a path to a project", rules 1-4.
    public static func assign(_ path: String?, repos: [String]) -> ProjectKey {
        guard let path, !path.isEmpty else { return .noRepo }
        let p = WorktreeInspector.resolved(path)
        // 1. Inside a known repo's .claude/worktrees (existing or not).
        if let r = repos.first(where: { p.hasPrefix($0 + "/.claude/worktrees/") }) { return .repo(r) }
        // 2. Walk up the existing part to the first `.git` folder (a `.git` file is stepped over).
        var dir = p
        while !dir.isEmpty, dir != "/" {
            if FileManager.default.fileExists(atPath: dir), hasGitFolder(dir) { return .repo(dir) }
            dir = (dir as NSString).deletingLastPathComponent
        }
        // 3. Gone, with no repo above it.
        if !FileManager.default.fileExists(atPath: p) { return .gone(URL(fileURLWithPath: path).standardizedFileURL.path) }
        // 4.
        return .noRepo
    }
}

public struct ProjectSession: Sendable, Identifiable, Equatable {
    public var id: String
    /// `customTitle`, in memory only.
    public var title: String?
    public var cwd: String?
    /// Main transcript files (two when the same id is in two folders).
    public var paths: [String]
    /// Transcripts plus their `<id>/` folders.
    public var bytes: Int64
    public var subagentCount: Int?
    public var lastActivity: Double?
    /// Read by this scan (in the `--days` window).
    public var inWindow: Bool
    /// The worktree it ran in, when its cwd is inside `<repo>/.claude/worktrees/<name>`.
    public var worktree: String?
    public var flags: [HealthFlag]
    /// Whether `cwd` exists, from the transcript file the cwd was read from; nil when not known.
    public var cwdState: CwdState?

    public init(id: String, title: String?, cwd: String?, paths: [String], bytes: Int64, subagentCount: Int?,
                lastActivity: Double?, inWindow: Bool, worktree: String?, flags: [HealthFlag], cwdState: CwdState? = nil) {
        self.cwdState = cwdState
        self.id = id; self.title = title; self.cwd = cwd; self.paths = paths; self.bytes = bytes
        self.subagentCount = subagentCount; self.lastActivity = lastActivity; self.inWindow = inWindow
        self.worktree = worktree; self.flags = flags
    }
}

public struct Project: Sendable, Identifiable {
    public enum Kind: Sendable { case repo, gone, noRepo }
    public var id: String
    public var kind: Kind
    public var name: String
    public var path: String?
    public var sessions: [ProjectSession] = []
    public var worktrees: [WorktreeReport] = []
    public var branches: [BranchInfo] = []
    public var branchesFailed = false
    /// Short name of the repo's default branch (`main`); nil when unknown.
    public var defaultName: String?
    /// For a repo: folders of its gone worktrees. For a gone project: its own folders.
    public var folders: [FolderInventory] = []
    public var leftovers: [SessionLeftover] = []

    public init(id: String, kind: Kind, name: String, path: String?, sessions: [ProjectSession] = [],
                worktrees: [WorktreeReport] = [], branches: [BranchInfo] = [], branchesFailed: Bool = false,
                folders: [FolderInventory] = [], leftovers: [SessionLeftover] = [], defaultName: String? = nil) {
        self.id = id; self.kind = kind; self.name = name; self.path = path; self.sessions = sessions
        self.worktrees = worktrees; self.branches = branches; self.branchesFailed = branchesFailed
        self.folders = folders; self.leftovers = leftovers; self.defaultName = defaultName
    }

    /// What phase 2 could offer: safe worktrees, selectable branches (0 bytes), transcripts and
    /// leftovers of sessions not in use, gone folders removable as a whole (counted once with their sessions).
    public func removableBytes(_ live: LiveState) -> Int64 {
        let wt = worktrees.filter(\.safeToRemove).reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
        let tr = sessions.filter { !live.inUse($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
        let lo = leftovers.filter { !live.inUse($0.sessionId) }.reduce(Int64(0)) { $0 + $1.bytes }
        // A whole folder's sessions are already in `sessions` when they belong here; add only the rest of it.
        let ids = Set(sessions.map(\.id))
        let fo = folders.filter { $0.removableWhole && !$0.sessions.contains { live.inUse($0.id) } }
            .reduce(Int64(0)) { acc, f in acc + max(0, f.sizeBytes - f.sessions.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.bytes }) }
        return wt + tr + lo + fo
    }

    public func inUseBytes(_ live: LiveState) -> Int64 {
        let wt = worktrees.filter { !$0.safeToRemove }.reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
        let tr = sessions.filter { live.inUse($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
        return wt + tr
    }
}

/// Which sessions are live now. With `unknown` (the sessions folder could not be read) every
/// session counts as in use, so nothing tied to a session is offered.
public struct LiveState: Sendable, Equatable {
    public var sessionIds: Set<String>
    public var unknown: Bool
    public init(sessionIds: Set<String>, unknown: Bool) { self.sessionIds = sessionIds; self.unknown = unknown }
    public func inUse(_ sessionId: String) -> Bool { unknown || sessionIds.contains(sessionId) }
}

public struct ProjectInventory: Sendable {
    public var projects: [Project]
    public var generatedAt: Double
    public init(projects: [Project], generatedAt: Double) { self.projects = projects; self.generatedAt = generatedAt }
}

public enum ProjectBuilder {
    public struct Input {
        public var summaries: [TranscriptSummary]
        public var folders: [FolderInventory]
        public var worktrees: [WorktreeReport]
        public var repos: [String]
        /// Per repo (resolved path); a repo missing here had no branch listing.
        public var branches: [String: [BranchInfo]]
        public var branchesFailed: Set<String>
        public var leftovers: [SessionLeftover]
        public var healthFlags: [String: [HealthFlag]]
        /// `ProjectAssigner.assign` in production; injectable for tests.
        public var assign: (String?, [String]) -> ProjectKey = ProjectAssigner.assign
        /// Per repo (resolved path): short name of its default branch.
        public var defaults: [String: String] = [:]
    }

    /// Spec: merged first, then "no own commits", then unmerged (by merge state only; the default's
    /// local branch sorts like any other).
    static func branchRank(_ b: BranchInfo) -> Int {
        if b.merged { return b.noOwnCommits ? 1 : 0 }
        return 2
    }

    public static func readTitle(transcriptPath: String) -> String? {
        let folder = (transcriptPath as NSString).deletingPathExtension
        let f = folder + "/custom-title.json"
        var st = stat()
        // Neither the session folder nor the file may be a link out of the transcript's directory.
        guard SessionFiles.isInside(f, root: (transcriptPath as NSString).deletingLastPathComponent),
              lstat(f, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              let d = FileManager.default.contents(atPath: f),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let t = o["customTitle"] as? String, !t.isEmpty else { return nil }
        return t
    }

    public static func build(_ i: Input, now: Double, title: (String) -> String? = readTitle) -> ProjectInventory {
        var projects: [ProjectKey: Project] = [:]
        func project(_ k: ProjectKey) -> Project {
            if let p = projects[k] { return p }
            switch k {
            case .repo(let p): return Project(id: k.id, kind: .repo, name: (p as NSString).lastPathComponent, path: p)
            case .gone(let p): return Project(id: k.id, kind: .gone, name: (p as NSString).lastPathComponent, path: p)
            case .noRepo: return Project(id: k.id, kind: .noRepo, name: "No repo", path: nil)
            }
        }
        func update(_ k: ProjectKey, _ f: (inout Project) -> Void) { var p = project(k); f(&p); projects[k] = p }
        for r in i.repos { update(.repo(r)) { _ in } }
        update(.noRepo) { _ in } // always present: live sessions outside any repo land here

        // Sessions: every transcript on disk, joined with this scan's summaries; one row per id.
        let byId = Dictionary(i.summaries.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        var sessions: [String: ProjectSession] = [:]
        // The cwd and its state come from one file: the summary's file when there is a summary, else the first.
        var chosen: [String: FolderSession] = [:]
        for f in i.folders {
            for s in f.sessions {
                let isSummaryFile = byId[s.id].map { URL(fileURLWithPath: $0.path).standardizedFileURL.path == URL(fileURLWithPath: s.path).standardizedFileURL.path } ?? false
                if chosen[s.id] == nil || isSummaryFile { chosen[s.id] = s }
            }
        }
        for f in i.folders {
            for s in f.sessions {
                let sum = byId[s.id]
                var row = sessions[s.id] ?? ProjectSession(
                    id: s.id, title: nil, cwd: sum?.cwd ?? chosen[s.id]?.cwd, paths: [], bytes: 0,
                    subagentCount: sum?.subagentCount, lastActivity: sum?.lastTimestamp ?? s.lastModified,
                    inWindow: sum != nil, worktree: nil, flags: i.healthFlags[s.id] ?? [], cwdState: chosen[s.id]?.cwdState)
                row.paths.append(s.path)
                row.bytes += s.bytes // this file and its folder; a duplicate id adds its own file, not the summary again
                sessions[s.id] = row
            }
        }
        var keyOf: [String: ProjectKey] = [:]
        for var s in sessions.values {
            let k = (s.cwd == nil || s.cwdState == .undetermined) ? ProjectKey.noRepo : i.assign(s.cwd, i.repos)
            if case .repo(let r) = k, let c = s.cwd.map(WorktreeInspector.resolved), c.hasPrefix(r + "/.claude/worktrees/") {
                let name = c.dropFirst((r + "/.claude/worktrees/").count).split(separator: "/").first.map(String.init) ?? ""
                s.worktree = r + "/.claude/worktrees/" + name
            }
            s.title = s.paths.lazy.compactMap(title).first
            keyOf[s.id] = k
            update(k) { $0.sessions.append(s) }
        }
        // Worktrees: by their repo; not a worktree of it → no repo.
        for w in i.worktrees {
            let k: ProjectKey = w.blockers.contains("not_a_worktree") ? .noRepo : .repo(WorktreeInspector.resolved(w.repo))
            update(k) { $0.worktrees.append(w) }
        }
        for (r, b) in i.branches { update(.repo(r)) { $0.branches = b } }
        for (r, n) in i.defaults { update(.repo(r)) { $0.defaultName = n } }
        for r in i.branchesFailed { update(.repo(r)) { $0.branchesFailed = true } }
        // Folders: by their most recent session's cwd; a repo keeps only folders of its gone worktrees.
        for f in i.folders {
            guard let newest = f.sessions.max(by: { ($0.lastModified ?? 0) < ($1.lastModified ?? 0) }) else { continue }
            // Spec rule 4: unknown cwd (nil, or undetermined such as an unmounted volume) → "No repo", never "gone".
            let k = (newest.cwd == nil || newest.cwdState == .undetermined) ? ProjectKey.noRepo : i.assign(newest.cwd, i.repos)
            switch k {
            case .gone: update(k) { $0.folders.append(f) }
            case .repo(let r):
                if newest.cwdState == .gone, newest.cwd.map(WorktreeInspector.resolved)?.hasPrefix(r + "/.claude/worktrees/") == true {
                    update(k) { $0.folders.append(f) }
                }
            case .noRepo:
                // Only unknown-cwd folders are shown under "No repo" (with an "unknown folder" tag).
                if newest.cwd == nil || newest.cwdState == .undetermined { update(k) { $0.folders.append(f) } }
            }
        }
        // Leftovers: by their session; none → no repo.
        for l in i.leftovers { update(keyOf[l.sessionId] ?? .noRepo) { $0.leftovers.append(l) } }

        let list = projects.values.map { p -> Project in
            var p = p
            p.sessions.sort { ($0.lastActivity ?? 0) > ($1.lastActivity ?? 0) }
            p.worktrees = Leftovers.ordered(p.worktrees)
            p.branches.sort { (branchRank($0), $0.name) < (branchRank($1), $1.name) }
            p.folders.sort { $0.sizeBytes > $1.sizeBytes }
            return p
        }.filter { $0.kind != .gone || !$0.sessions.isEmpty || !$0.folders.isEmpty || !$0.leftovers.isEmpty || !$0.worktrees.isEmpty }
        return ProjectInventory(projects: list.sorted { $0.name.lowercased() < $1.name.lowercased() }, generatedAt: now)
    }
}
