import AppKit
import Foundation
import SessionMonitorCore

/// A README parsed for the details pane.
public struct ReadmeDoc: Equatable, Sendable {
    public var fileName: String
    public var truncated: Bool
    public var blocks: [MarkdownBlock]
    public init(_ r: Readme) { fileName = r.fileName; truncated = r.truncated; blocks = MarkdownBlocks.parse(r.text) }
}

public enum ReadmeState: Equatable {
    case loading, missing
    case loaded(ReadmeDoc)
}

public struct RemovalProgress: Equatable, Sendable {
    public var done: Int
    public var total: Int
}

/// Runs scans off the main thread and publishes the merged report.
/// Fast scan (live sessions only, no leftovers) every `fastInterval`; with the transcript
/// cache it reads only bytes appended since the previous scan (tens of ms);
/// full scan (14-day window + leftovers) every `fullInterval` or on demand.
@MainActor
public final class Store: ObservableObject {
    @Published public private(set) var report: Report? { didSet { projectsInputs &+= 1 } }
    @Published public private(set) var inventory: ProjectInventory? { didSet { projectsInputs &+= 1; readmeGen &+= 1 } }
    @Published public private(set) var fullScanning = false
    @Published public private(set) var lastFullScan: Date?
    @Published public private(set) var lastFastScan: Date?
    /// A removal batch is running: scans wait (their results could race the steps).
    @Published public private(set) var removing = false
    @Published public private(set) var removalProgress: RemovalProgress?
    /// False while the main window is closed. SwiftUI keeps a closed window's views alive and still observing
    /// the store, so without it the closed window rebuilt its section on every refresh. A store property, not
    /// view state: a state change made as the window disappears never reaches its views.
    @Published public var windowShown = true

    /// Where the window should go next; `routeID` changes on every `open`, even for the same route.
    @Published public private(set) var route: Route?
    @Published public private(set) var routeID = UUID()

    public let claudeDir: URL
    public let projectsDir: URL
    public var fastInterval: TimeInterval = 10
    public var fullInterval: TimeInterval = 600

    private var full: Report?
    /// Shared by fast and full scans: after the first full scan, each scan reads only new bytes.
    private let cache = TranscriptCache()
    private let cacheURL: URL
    private var cacheLoaded = false
    /// True once a full scan (which loads the saved cache first) has finished.
    private var cacheReady = false
    private var quitObserver: NSObjectProtocol?
    /// Bumped when a full scan starts; a fast scan started before that is discarded.
    private var generation = 0
    private var fastRunning = false
    /// Bumped when any scan starts; each scan remembers its own value to order results.
    private var scanSeq = 0
    /// The last fast scan merged into `report`, its start sequence number and its resolved paths: a full scan that
    /// started before it would otherwise overwrite its newer live state when it completes.
    private var lastFast: (report: Report, seq: Int, resolved: [String: String])? { didSet { projectsInputs &+= 1 } }
    /// The last full scan's resolved worktree paths: a fast scan that started before that full scan finished
    /// only knew the older worktree list.
    private var fullResolved: [String: String] = [:] { didSet { projectsInputs &+= 1 } }
    private var timer: Timer?
    private var started = false

    public init(claudeDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude"),
                projectsDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects"),
                cacheURL: URL = TranscriptCache.defaultURL) {
        self.claudeDir = claudeDir
        self.projectsDir = projectsDir
        self.cacheURL = cacheURL
    }

    public func start() {
        guard !started else { return }
        started = true
        // Keep what was read since the last full scan for the next launch.
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveForQuit() }
        }
        refreshFull()
        timer = Self.makeTimer(interval: fastInterval) { [weak self] in
            self?.tick()
        }
    }

    /// A repeating timer in the `.common` modes, so it keeps firing while a menu or popover is tracking
    /// (`.eventTracking`), which the default mode does not.
    static func makeTimer(interval: TimeInterval, block: @escaping @MainActor () -> Void) -> Timer {
        let t = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { block() } }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// Saves what was read since the last full scan. Not before the first full scan has
    /// finished: until then the cache may not be loaded yet, and saving would replace the file
    /// with an empty cache (the first full scan saves on its own).
    func saveForQuit() {
        guard cacheReady else { return }
        _ = try? cache.saveIfDirty(to: cacheURL)
    }

    enum TickAction: Equatable { case full, fast }

    /// A full scan only when due and none is running: `lastFullScan` is not updated until it ends, so
    /// without the `fullScanning` check every tick during a long full scan would pick `.full` (a no-op)
    /// and fast scans would stop.
    nonisolated static func tickAction(lastFullScan: Date?, now: Date, fullInterval: TimeInterval,
                                       fullScanning: Bool) -> TickAction {
        if !fullScanning, let last = lastFullScan, now.timeIntervalSince(last) >= fullInterval { return .full }
        return .fast
    }

    /// A full scan that could not read the sessions folder has no count of open tasks in ended sessions
    /// (a fast scan cannot make one). Once a fast scan reads the folder again, run a full scan early,
    /// at most once a minute in case the folder keeps flapping.
    nonisolated static func fullAfterRecovery(fullHadError: Bool, fastHasError: Bool, lastFullScan: Date?,
                                              now: Date) -> Bool {
        guard fullHadError, !fastHasError, let last = lastFullScan else { return false }
        return now.timeIntervalSince(last) >= 60
    }

    private func tick() {
        switch Self.tickAction(lastFullScan: lastFullScan, now: Date(), fullInterval: fullInterval,
                               fullScanning: fullScanning) {
        case .full: refreshFull()
        case .fast: refreshFast()
        }
    }

    /// Shows a report without scanning (snapshot rendering, previews).
    public func show(_ r: Report) {
        full = r
        report = r
        lastFullScan = Date()
        lastFastScan = Date()
    }

    /// The resolved form of a path the scans already resolved (live cwds, worktrees); anything else comes back
    /// unchanged. Never calls realpath, so views can use it on the main actor.
    public func resolvedPath(_ p: String) -> String {
        lastFast?.resolved[p] ?? fullResolved[p] ?? p
    }

    /// Shows a report and inventory without scanning (snapshots).
    public func show(_ r: Report, inventory: ProjectInventory?) {
        show(r)
        self.inventory = inventory
    }

    public func open(_ r: Route) {
        route = r
        routeID = UUID()
    }

    /// The pending route, cleared so it is applied once (a later plain "Open window" keeps the
    /// stored section instead of jumping back to an old route).
    public func takeRoute() -> Route? {
        defer { route = nil }
        return route
    }

    /// A fast scan may run during a full scan (which takes seconds to minutes) so live state keeps
    /// updating, but only once the cache is loaded (`cacheReady`); before that it would race `cache.load`.
    /// Generations keep results ordered: a fast scan started before a full scan began is discarded
    /// (`gen` differs); one started after merges onto the new `full` via `Merge.step`, and its data is
    /// at least as new as that base. A fast scan finishing after the full result also merges onto it.
    nonisolated static func canRunFast(fastRunning: Bool, fullScanning: Bool, cacheReady: Bool) -> Bool {
        !fastRunning && (!fullScanning || cacheReady)
    }

    /// True when a fast scan started after the full scan did, so its live state is the newer one.
    /// Compares scan sequence numbers, not wall-clock times (a clock step or equal timestamps misorder).
    nonisolated static func fastIsNewer(lastFastSeq: Int?, fullSeq: Int) -> Bool {
        guard let lastFastSeq else { return false }
        return lastFastSeq > fullSeq
    }

    /// Resolved-path maps layered: `preferred` entries win, `fallback` covers paths only it knows.
    nonisolated static func mergedResolved(preferred: [String: String], fallback: [String: String]) -> [String: String] {
        fallback.merging(preferred) { _, p in p }
    }

    public func refreshFast() {
        guard !removing else { return }
        guard Self.canRunFast(fastRunning: fastRunning, fullScanning: fullScanning, cacheReady: cacheReady) else { return }
        fastRunning = true
        scanSeq += 1
        let seq = scanSeq
        let gen = generation
        var opts = ScanOptions(claudeDir: claudeDir, projectsDir: nil, days: 0,
                               now: Date().timeIntervalSince1970, includeLeftovers: false)
        opts.cache = cache
        let worktreePaths = (full?.leftovers?.worktrees ?? []).map(\.path)
        Task.detached(priority: .utility) {
            let r = Scanner.run(opts)
            // realpath can block on a stalled mount: resolve here, not on the main actor.
            var resolvedPaths: [String: String] = [:]
            for p in r.live.compactMap(\.cwd) + r.live.flatMap({ $0.cwds ?? [] }) + worktreePaths {
                resolvedPaths[p] = WorktreeInspector.resolved(p)
            }
            let mine = resolvedPaths
            await MainActor.run {
                self.fastRunning = false
                guard gen == self.generation else { return }
                let resolvedMap = Self.mergedResolved(preferred: mine, fallback: self.fullResolved)
                self.report = Merge.step(full: &self.full, fast: r, resolve: { resolvedMap[$0] ?? $0 })
                self.lastFastScan = Date()
                self.lastFast = (r, seq, resolvedMap)
                if Self.fullAfterRecovery(fullHadError: self.full?.stats.sessionsDirError != nil,
                                          fastHasError: r.stats.sessionsDirError != nil,
                                          lastFullScan: self.lastFullScan, now: Date()) {
                    self.refreshFull()
                }
            }
        }
    }

    public func refreshFull() {
        guard !removing else { return }
        guard !fullScanning else { return }
        fullScanning = true
        generation += 1
        scanSeq += 1
        let fullSeq = scanSeq
        var opts = ScanOptions(claudeDir: claudeDir, projectsDir: projectsDir, days: 14,
                               now: Date().timeIntervalSince1970, includeLeftovers: true)
        opts.cache = cache
        opts.pruneCache = true
        opts.includeProjects = true
        let loadFirst = !cacheLoaded
        cacheLoaded = true
        let cache = cache, cacheURL = cacheURL
        Task.detached(priority: .utility) {
            if loadFirst { cache.load(from: cacheURL) }
            let res = Scanner.scan(opts)
            let r = res.report
            let inv = res.inventory
            _ = try? cache.saveIfDirty(to: cacheURL)
            // realpath can block on a stalled mount: resolve the new worktrees off the main actor.
            var fullMap: [String: String] = [:]
            for p in (r.leftovers?.worktrees ?? []).map(\.path) + r.live.compactMap(\.cwd) { fullMap[p] = WorktreeInspector.resolved(p) }
            let resolvedNow = fullMap
            await MainActor.run {
                self.fullResolved = resolvedNow
                self.inventory = inv
                self.fullScanning = false
                self.cacheReady = true
                self.full = Merge.carryOver(oldFull: self.full, newFull: r, since: opts.now, bornAfter: { path in
                    // A creation-date lookup on the main actor, but only for the few old-only entries.
                    let created = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.creationDateKey]))?.creationDate
                    return (created?.timeIntervalSince1970 ?? 0) > opts.now
                })
                if let f = self.lastFast, Self.fastIsNewer(lastFastSeq: f.seq, fullSeq: fullSeq) {
                    let map = Self.mergedResolved(preferred: resolvedNow, fallback: f.resolved)
                    self.report = Merge.step(full: &self.full, fast: f.report, resolve: { map[$0] ?? $0 })
                } else {
                    self.report = self.full ?? r
                }
                self.lastFullScan = Date()
                self.lastFastScan = Date()
            }
        }
    }

    /// Runs the steps off the main actor, after any running scan and with no scan in between; each item is
    /// checked again against a fresh live-only scan (sessions folder + `kill(pid, 0)`). Then what went leaves the
    /// page at once, and a full scan follows.
    public func remove(_ items: [RemovalItem]) async -> [RemovalResult] {
        removing = true
        removalProgress = RemovalProgress(done: 0, total: items.count)
        while fullScanning || fastRunning { try? await Task.sleep(for: .milliseconds(100)) }
        let claudeDir = claudeDir, cache = cache
        let results = await Task.detached(priority: .userInitiated) { [weak self] in
            let remover = Remover(roots: RemovalRoots(claudeDir: claudeDir), recheck: {
                var o = ScanOptions(claudeDir: claudeDir, projectsDir: nil, days: 0,
                                    now: Date().timeIntervalSince1970, includeLeftovers: false)
                o.cache = cache
                return RecheckContext(report: Scanner.run(o))
            })
            return remover.run(items, progress: { n, total in
                // A late update after the batch ended must not bring the progress back.
                Task { @MainActor in if self?.removing == true { self?.removalProgress = RemovalProgress(done: n, total: total) } }
            })
        }.value
        drop(results)
        removing = false
        removalProgress = nil
        refreshFull()
        return results
    }

    /// Takes what a batch removed out of the current report and inventory, so the page stops offering it while the
    /// next full scan (seconds to a minute) runs. `full` too: a fast scan in between merges onto it.
    func drop(_ results: [RemovalResult]) {
        guard results.contains(where: { if case .skipped = $0.outcome { false } else { true } }) else { return }
        if let l = full?.leftovers { full?.leftovers = l.removing(results) }
        if let l = report?.leftovers { report?.leftovers = l.removing(results) }
        inventory = inventory?.removing(results)
    }

    /// The last full scan's report, which fast scans merge onto (tests).
    var fullReport: Report? { full }

    /// Ignored files of the worktrees in a preview, listed off the main actor.
    public func ignoredSummaries(_ worktrees: [String]) async -> [String: IgnoredSummary] {
        await Task.detached(priority: .userInitiated) {
            Dictionary(worktrees.map { ($0, IgnoredSummary.of(worktree: $0)) }, uniquingKeysWith: { a, _ in a })
        }.value
    }

    // MARK: Projects page

    /// What the Projects page shows for one project.
    public struct ProjectPage: Equatable {
        public var rows: [ProjectItemRow]
        public var removables: [String: Removable]
    }

    /// How many times each Projects build ran (tests).
    struct ProjectsBuilds: Equatable { var list = 0, header = 0, page = 0 }
    private(set) var projectsBuilds = ProjectsBuilds()
    /// Bumped when anything the Projects rows are built from changes (report, inventory, resolved paths).
    private var projectsInputs = 0
    // Each keeps the last build. A rebuild that comes out equal returns the old value, so SwiftUI's
    // comparison of old and new view inputs stops at the shared array storage.
    private var listMemo: (inputs: Int, list: [ProjectListRow])?
    private var headerMemo: (inputs: Int, id: String, header: (title: String, path: String?, summary: String)?)?
    private var pageMemo: (inputs: Int, id: String, now: Double, page: ProjectPage?)?

    public func projectList() -> [ProjectListRow]? {
        guard let inv = inventory else { return nil }
        if let m = listMemo, m.inputs == projectsInputs { return m.list }
        projectsBuilds.list += 1
        let new = ProjectRows.list(inv, report: report, resolve: resolvedPath)
        let list = listMemo.map(\.list) == new ? listMemo!.list : new
        listMemo = (projectsInputs, list)
        return list
    }

    public func projectHeader(_ id: String) -> (title: String, path: String?, summary: String)? {
        guard let inv = inventory else { return nil }
        if let m = headerMemo, m.inputs == projectsInputs, m.id == id { return m.header }
        projectsBuilds.header += 1
        let h = ProjectRows.header(id, inv, report: report, resolve: resolvedPath)
        headerMemo = (projectsInputs, id, h)
        return h
    }

    public func projectPage(_ id: String, now: Double) -> ProjectPage? {
        if let m = pageMemo, m.inputs == projectsInputs, m.id == id, m.now == now { return m.page }
        return buildPage(id, now: now)
    }

    private func buildPage(_ id: String, now: Double) -> ProjectPage? {
        guard let inv = inventory, id == ProjectRows.goneId || inv.projects.contains(where: { $0.id == id }) else {
            pageMemo = (projectsInputs, id, now, nil)
            return nil
        }
        projectsBuilds.page += 1
        var page = ProjectPage(rows: ProjectRows.page(id, inv, report: report, now: now, resolve: resolvedPath),
                               removables: RemovalSelection.removables(id, inv, report: report, resolve: resolvedPath))
        if let old = pageMemo?.page, pageMemo?.id == id {
            if old.rows == page.rows { page.rows = old.rows }
            if old.removables == page.removables { page.removables = old.removables }
        }
        pageMemo = (projectsInputs, id, now, page)
        return page
    }

    /// A row of a project page, children included. Uses the page already built for the window when there
    /// is one, whatever minute it was built for (the details pane keeps its own clock).
    public func projectRow(_ rowId: String, now: Double) -> ProjectItemRow? {
        guard var p = ProjectRows.project(ofRow: rowId) else { return nil }
        if p.hasPrefix("gone:") { p = ProjectRows.goneId } // gone projects share one page
        let page = pageMemo.flatMap { $0.inputs == projectsInputs && $0.id == p ? $0.page : nil } ?? projectPage(p, now: now)
        return page?.rows.lazy.flatMap { [$0] + $0.children }.first { $0.id == rowId }
    }

    // MARK: README of the selected project

    /// Bumped with each new inventory (a full scan): cached READMEs are read again, once, when next asked for.
    private var readmeGen = 0
    /// Per project path. Not @Published: `objectWillChange` is sent only when a read changes what is shown.
    private var readmeCache: [String: (gen: Int, state: ReadmeState)] = [:]
    private var readmeTasks: [String: Task<Void, Never>] = [:]
    /// The read whose result still counts, per folder; a read whose token was withdrawn drops its result.
    private var readmeTokens: [String: UUID] = [:]
    /// Reads and parses one project's README; runs off the main actor. Replaced in tests.
    var readmeLoader: @Sendable (String) -> ReadmeDoc? = { Readme.load(inProject: $0).map(ReadmeDoc.init) }

    /// The README of a repo project for the details pane; nil for "No repo", gone and unknown projects.
    /// Starts a read the first time a project is asked for, and once after each full scan; until it
    /// finishes, the last value read (or `.loading`) is returned.
    public func readme(for projectId: String) -> ReadmeState? {
        guard let p = inventory?.projects.first(where: { $0.id == projectId }), p.kind == .repo, let dir = p.path else { return nil }
        let entry = readmeCache[dir]
        if entry?.gen != readmeGen, readmeTasks[dir] == nil { startReadme(dir) }
        return entry?.state ?? .loading
    }

    /// The running read for a project folder (tests).
    func readmeTask(forPath dir: String) -> Task<Void, Never>? { readmeTasks[dir] }

    /// Shows a README for a repo project at once, as if just read, until the next full scan reads the real one.
    /// For snapshots of sample data, whose folders do not exist and which render without waiting.
    public func showReadme(_ r: Readme, forProject projectId: String) {
        guard let p = inventory?.projects.first(where: { $0.id == projectId }), p.kind == .repo, let dir = p.path else { return }
        readmeTokens[dir] = nil // a read already running must not replace it
        readmeTasks[dir] = nil
        readmeCache[dir] = (readmeGen, .loaded(ReadmeDoc(r)))
        objectWillChange.send()
    }

    private func startReadme(_ dir: String) {
        let gen = readmeGen, load = readmeLoader, token = UUID()
        readmeTokens[dir] = token
        readmeTasks[dir] = Task { [weak self] in
            let doc = await Task.detached(priority: .utility) { load(dir) }.value
            guard let self, self.readmeTokens[dir] == token else { return }
            self.readmeTokens[dir] = nil
            self.readmeTasks[dir] = nil
            let state: ReadmeState = doc.map { .loaded($0) } ?? .missing
            if self.readmeCache[dir]?.state != state { self.objectWillChange.send() }
            self.readmeCache[dir] = (gen, state)
        }
    }
}
