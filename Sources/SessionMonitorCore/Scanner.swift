import Foundation

public struct ScanOptions: Sendable {
    public var claudeDir: URL
    /// Root that holds repos with `.claude/worktrees`. nil skips the worktree inventory.
    public var projectsDir: URL?
    /// Transcripts modified in the last `days` days are scanned (plus every live session's).
    public var days: Double
    public var now: Double
    public var includeLeftovers: Bool
    public var thresholds = Thresholds()
    /// Reuse earlier reads: only bytes appended since the last scan are read. nil = read all.
    public var cache: TranscriptCache?
    /// After the scan, drop cache entries for transcripts this scan did not pick (left the window).
    /// Only for window scans: a live-only scan picks a subset.
    public var pruneCache = false
    /// Also build the Projects inventory (needs `includeLeftovers`). Full scans only.
    public var includeProjects = false
    /// Where task output lives (`/private/tmp/claude-<uid>`); tests point it elsewhere.
    public var tmpRoot: URL = SessionFiles.defaultTmpRoot

    public init(claudeDir: URL, projectsDir: URL?, days: Double, now: Double, includeLeftovers: Bool) {
        self.claudeDir = claudeDir; self.projectsDir = projectsDir; self.days = days
        self.now = now; self.includeLeftovers = includeLeftovers
    }
}

public struct LiveSessionReport: Codable, Sendable {
    public var pid: Int32
    public var sessionId: String
    public var name: String?
    public var cwd: String?
    public var entrypoint: String?
    public var status: String?
    public var waitingFor: String?
    public var statusAgeSeconds: Double?
    public var startedAt: Double?
    public var version: String?
    public var transcriptFound: Bool
    public var lastActivity: Double?
    public var activeSeconds: Double?
    public var maxContextTokens: Int?
    public var compactions: Int?
    public var openBackgroundTasks: Int
    public var flags: [HealthFlag]
    /// Main transcript file, when one was found.
    public var transcriptPath: String? = nil
    /// Every cwd the session's transcripts record (main and subagents); nil when no transcript was found.
    public var cwds: [String]? = nil
}

public struct TaskReport: Codable, Sendable {
    public var id: String
    public var sessionId: String
    public var sessionName: String?
    public var cwd: String?
    public var tool: String
    public var label: String
    public var startedAt: Double?
    public var ageSeconds: Double?
    public var state: TaskState
    public var outputPath: String?
    public var outputBytes: Int64?
    public var outputIdleSeconds: Double?
    /// true when a subagent of the session started it; absent for the session's own tasks.
    public var subagent: Bool?
}

public struct SessionHealth: Codable, Sendable {
    public var sessionId: String
    public var cwd: String?
    public var live: Bool
    public var lastActivity: Double?
    public var activeSeconds: Double
    public var tokens: TokenTotals
    public var maxContextTokens: Int
    public var compactions: Int
    public var subagentCount: Int
    public var flags: [HealthFlag]
    public var transcriptPath: String? = nil
}

public struct Leftovers: Encodable, Sendable {
    public var worktrees: [WorktreeReport]
    public var worktreeBytes: Int64
    public var safeWorktreeBytes: Int64
    /// Transcript folders whose recorded cwd no longer exists, or could not be determined.
    public var transcriptFolders: [TranscriptFolder]
    public var goneFolderBytes: Int64
}

public struct ScanStats: Codable, Sendable {
    public var transcriptsScanned: Int
    /// Total size of the scanned transcripts, subagent transcripts included.
    public var bytesScanned: Int
    /// Bytes actually read this run (smaller than bytesScanned when a cache was used).
    public var bytesRead: Int
    public var scanErrors: Int
    public var openTasksInEndedSessions: Int
    public var durationMs: Int
    /// Why `~/.claude/sessions` could not be listed, or a session file in it could not be read: the live
    /// list is then incomplete (nil when everything was read, or the folder does not exist yet).
    public var sessionsDirError: String? = nil
}

public struct Report: Encodable, Sendable {
    public var schemaVersion = 1
    public var generatedAt: String
    public var claudeDir: String
    public var windowDays: Double
    public var thresholds: Thresholds
    public var live: [LiveSessionReport]
    /// PIDs with a sessions/<pid>.json whose process is gone.
    public var staleSessionFiles: [Int32]
    public var needsYou: [NeedsYouItem]
    public var backgroundTasks: [TaskReport]
    public var health: [SessionHealth]
    public var leftovers: Leftovers?
    public var stats: ScanStats
}

public struct ScanResult: Sendable {
    public var report: Report
    public var inventory: ProjectInventory?
}

public enum ReportEncoder {
    public static func json(_ r: Report) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(r)
    }
}

/// Collects results from concurrent work.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&value); lock.unlock() }
    var get: T { lock.lock(); defer { lock.unlock() }; return value }
}

public enum Scanner {
    /// The worktrees that say which branches are checked out: the scan's own listing when it worked, else a
    /// fresh one; nil when both fail.
    static func worktreesForBranches(_ m: WorktreeMembership?, list: () -> [WorktreeEntry]?) -> [WorktreeEntry]? {
        if case .entries(let e)? = m { return e }
        return list()
    }

    public static func run(_ o: ScanOptions) -> Report { scan(o).report }

    public static func scan(_ o: ScanOptions) -> ScanResult {
        let started = Date()
        let th = o.thresholds
        let fm = FileManager.default

        let (sessions, sessionsDirError) = LiveSession.list(sessionsDir: o.claudeDir.appendingPathComponent("sessions"))
        let alivePids = Set(sessions.filter { ProcessProbe.isAlive($0) }.map(\.pid))
        let live = sessions.filter { alivePids.contains($0.pid) }
        let liveIds = Set(live.map(\.sessionId))

        // Pick transcripts: recent ones plus every live session's.
        let projects = o.claudeDir.appendingPathComponent("projects")
        let cutoff = o.now - o.days * 86400
        var picked: [String: (URL, Double)] = [:]
        for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for f in files where f.pathExtension == "jsonl" {
                let sid = f.deletingPathExtension().lastPathComponent
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
                    .timeIntervalSince1970 ?? 0
                guard m >= cutoff || liveIds.contains(sid) else { continue }
                if let prev = picked[sid], prev.1 >= m { continue }
                picked[sid] = (f, m)
            }
        }
        let urls = picked.values.map(\.0)
        let results = Locked<[TranscriptSummary]>([])
        let errors = Locked(0)
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            // JSONSerialization objects are autoreleased; without a pool per file they pile up
            // on the worker threads until the whole scan ends.
            autoreleasepool {
                do {
                    let s = try o.cache.map { try $0.summary(url: urls[i], thresholds: th) }
                        ?? TranscriptScanner.scan(url: urls[i], thresholds: th)
                    results.mutate { $0.append(s) }
                } catch {
                    errors.mutate { $0 += 1 }
                }
            }
        }
        if o.pruneCache {
            // Listed paths may come back resolved (/var → /private/var), so match both forms.
            let real = realpath(projects.path, nil).map { p in defer { free(p) }; return String(cString: p) }
            let roots = Set([projects.path, real].compactMap { $0 }.map { $0 + "/" })
            o.cache?.retain(only: Set(urls.map(\.path)), under: Array(roots))
        }
        let summaries = Dictionary(results.get.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })

        // Background tasks of live sessions.
        let liveById = Dictionary(live.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        var tasks: [TaskReport] = []
        var endedOpen = 0
        var stuckBySession: [String: Int] = [:]
        for s in summaries.values {
            for t in s.backgroundTasks where t.isOpen {
                // With the live list incomplete an unmatched session may still be running: not counted.
                guard let ls = liveById[s.sessionId] else { if sessionsDirError == nil { endedOpen += 1 }; continue }
                let out = OutputFileState.stat(t.outputPath)
                let st = TaskAssessment.state(t, sessionAlive: true, output: out, now: o.now, thresholds: th)
                if st == .stuck { stuckBySession[s.sessionId, default: 0] += 1 }
                tasks.append(TaskReport(id: t.id, sessionId: s.sessionId, sessionName: ls.name, cwd: ls.cwd.flatMap { $0.isEmpty ? nil : $0 } ?? s.cwd,
                                        tool: t.tool, label: t.label, startedAt: t.startedAt,
                                        ageSeconds: t.startedAt.map { max(0, o.now - $0) }, state: st,
                                        outputPath: t.outputPath, outputBytes: out?.size,
                                        outputIdleSeconds: out.map { max(0, o.now - $0.mtime) },
                                        subagent: t.subagent))
            }
        }
        let stateRank: [TaskState: Int] = [.stuck: 0, .unknown: 1, .running: 2, .sessionEnded: 3]
        tasks.sort { (stateRank[$0.state]!, -($0.ageSeconds ?? 0)) < (stateRank[$1.state]!, -($1.ageSeconds ?? 0)) }

        var health: [SessionHealth] = []
        var flagsById: [String: [HealthFlag]] = [:]
        for s in summaries.values {
            let f = Health.flags(for: s, stuckTasks: stuckBySession[s.sessionId] ?? 0, thresholds: th)
            flagsById[s.sessionId] = f
            guard !f.isEmpty else { continue }
            health.append(SessionHealth(sessionId: s.sessionId, cwd: s.cwd, live: liveIds.contains(s.sessionId),
                                        lastActivity: s.lastTimestamp, activeSeconds: s.activeSeconds, tokens: s.tokens,
                                        maxContextTokens: s.maxContextTokens, compactions: s.compactions,
                                        subagentCount: s.subagentCount, flags: f, transcriptPath: s.path))
        }
        health.sort { ($0.live ? 1 : 0, $0.lastActivity ?? 0) > ($1.live ? 1 : 0, $1.lastActivity ?? 0) }

        let liveReports = live.map { ls -> LiveSessionReport in
            let s = summaries[ls.sessionId]
            return LiveSessionReport(pid: ls.pid, sessionId: ls.sessionId, name: ls.name, cwd: ls.cwd,
                                     entrypoint: ls.entrypoint, status: ls.status, waitingFor: ls.waitingFor,
                                     statusAgeSeconds: ls.statusUpdatedAt.map { max(0, o.now - $0) },
                                     startedAt: ls.startedAt, version: ls.version, transcriptFound: s != nil,
                                     lastActivity: s?.lastTimestamp, activeSeconds: s?.activeSeconds,
                                     maxContextTokens: s?.maxContextTokens, compactions: s?.compactions,
                                     openBackgroundTasks: s?.backgroundTasks.filter(\.isOpen).count ?? 0,
                                     flags: flagsById[ls.sessionId] ?? [], transcriptPath: s?.path,
                                     cwds: s?.cwds)
        }

        var worktreeLists: [String: WorktreeMembership] = [:]
        var leftovers: Leftovers?
        if o.includeLeftovers {
            let liveCwds = live.compactMap(\.cwd).map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            let wts = o.projectsDir.map { WorktreeInspector.discover(projectsDir: $0) } ?? []
            let sessionCwds = live.flatMap { summaries[$0.sessionId]?.cwds ?? [] }
            // One `git worktree list` per repo.
            let repoOf: @Sendable (URL) -> String = { u in u.standardizedFileURL.path.components(separatedBy: "/.claude/worktrees/").first ?? u.path }
            let lists = Locked<[String: WorktreeMembership]>([:])
            let repoPaths = Array(Set(wts.map(repoOf)))
            DispatchQueue.concurrentPerform(iterations: repoPaths.count) { i in
                let m: WorktreeMembership = WorktreeList.list(repo: repoPaths[i]).map { .entries($0) } ?? .failed
                lists.mutate { $0[repoPaths[i]] = m }
            }
            let membership = lists.get
            worktreeLists = membership
            let reports = Locked<[WorktreeReport]>([])
            DispatchQueue.concurrentPerform(iterations: wts.count) { i in
                let r = WorktreeInspector.inspect(wts[i], liveCwds: liveCwds, liveUnknown: sessionsDirError != nil, now: o.now,
                                                  sessionCwds: sessionCwds, membership: membership[repoOf(wts[i])] ?? .failed,
                                                  activeWindow: 1800)
                reports.mutate { $0.append(r) }
            }
            let w = Leftovers.ordered(reports.get)
            let folders = TranscriptFolders.index(projectsRoot: projects).filter { $0.cwdState != .exists }
                .sorted { ($0.cwdState == .gone ? 0 : 1, -$0.sizeBytes) < ($1.cwdState == .gone ? 0 : 1, -$1.sizeBytes) }
            leftovers = Leftovers(worktrees: w, worktreeBytes: w.reduce(0) { $0 + ($1.sizeBytes ?? 0) },
                                  safeWorktreeBytes: w.filter(\.safeToRemove).reduce(0) { $0 + ($1.sizeBytes ?? 0) },
                                  transcriptFolders: folders,
                                  goneFolderBytes: folders.filter { $0.cwdState == .gone }.reduce(0) { $0 + $1.sizeBytes })
        }

        let report = Report(generatedAt: ISOTime.format(o.now), claudeDir: o.claudeDir.path, windowDays: o.days,
                      thresholds: th, live: liveReports,
                      staleSessionFiles: sessions.filter { !alivePids.contains($0.pid) }.map(\.pid),
                      needsYou: NeedsYou.items(live: live, isAlive: { alivePids.contains($0) }, now: o.now),
                      backgroundTasks: tasks, health: health, leftovers: leftovers,
                      stats: ScanStats(transcriptsScanned: summaries.count,
                                       bytesScanned: summaries.values.reduce(0) { $0 + $1.bytes + $1.subagentBytes },
                                       bytesRead: summaries.values.reduce(0) { $0 + $1.bytesRead },
                                       scanErrors: errors.get, openTasksInEndedSessions: endedOpen,
                                       durationMs: Int(Date().timeIntervalSince(started) * 1000),
                                       sessionsDirError: sessionsDirError))

        var inventory: ProjectInventory?
        if o.includeProjects, let l = leftovers {
            let knownCwds = Dictionary(summaries.values.compactMap { s in s.cwd.map { (s.path, $0) } }, uniquingKeysWith: { a, _ in a })
            let folders = TranscriptFolders.inventory(projectsRoot: projects, knownCwds: knownCwds)
            // Repos the worktree scan visits, plus any repo root a session cwd walks up to (spec: Projects).
            let found = o.projectsDir.map { ProjectAssigner.repos(projectsDir: $0) } ?? []
            var repoSet = Set(found)
            for c in Set(folders.flatMap { $0.sessions.compactMap(\.cwd) } + live.compactMap(\.cwd)) {
                if case .repo(let r) = ProjectAssigner.assign(c, repos: found) { repoSet.insert(r) }
            }
            let repos = repoSet.sorted()
            let lists = worktreeLists // a `let` copy: a mutable local cannot be captured by the concurrent closure
            let branchOut = Locked<([String: [BranchInfo]], Set<String>)>(([:], []))
            let defaultNames = Locked<[String: String]>([:])
            DispatchQueue.concurrentPerform(iterations: repos.count) { i in
                let r = repos[i]
                let m = lists.first(where: { WorktreeInspector.resolved($0.key) == r })?.value
                // Without the worktree list "checked out in" is unknown: fail closed, no branch listing.
                let b = worktreesForBranches(m, list: { WorktreeList.list(repo: r) })
                    .flatMap { BranchInspector.list(repo: r, worktrees: $0) }
                branchOut.mutate { if let b { $0.0[r] = b } else { $0.1.insert(r) } }
                if b != nil, let d = BranchInspector.defaultRef(repo: r) {
                    defaultNames.mutate { $0[r] = BranchInspector.shortName(ofRef: d) }
                }
            }
            let input = ProjectBuilder.Input(
                summaries: Array(summaries.values), folders: folders, worktrees: l.worktrees, repos: repos,
                branches: branchOut.get.0, branchesFailed: branchOut.get.1,
                leftovers: SessionFiles.list(claudeDir: o.claudeDir, tmpRoot: o.tmpRoot), healthFlags: flagsById,
                defaults: defaultNames.get)
            inventory = ProjectBuilder.build(input, now: o.now)
        }
        return ScanResult(report: report, inventory: inventory)
    }
}
