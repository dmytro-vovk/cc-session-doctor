import Foundation
import SessionMonitorCore

/// Runs scans off the main thread and publishes the merged report.
/// Fast scan (live sessions only, no leftovers) every `fastInterval`; with the transcript
/// cache it reads only bytes appended since the previous scan (tens of ms);
/// full scan (14-day window + leftovers) every `fullInterval` or on demand.
@MainActor
public final class Store: ObservableObject {
    @Published public private(set) var report: Report?
    @Published public private(set) var fullScanning = false
    @Published public private(set) var lastFullScan: Date?
    @Published public private(set) var lastFastScan: Date?

    public let claudeDir: URL
    public let projectsDir: URL
    public var fastInterval: TimeInterval = 10
    public var fullInterval: TimeInterval = 600

    private var full: Report?
    /// Shared by fast and full scans: after the first full scan, each scan reads only new bytes.
    private let cache = TranscriptCache()
    /// Bumped when a full scan starts; a fast scan started before that is discarded.
    private var generation = 0
    private var fastRunning = false
    private var timer: Timer?
    private var started = false

    public init(claudeDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude"),
                projectsDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects")) {
        self.claudeDir = claudeDir
        self.projectsDir = projectsDir
    }

    public func start() {
        guard !started else { return }
        started = true
        refreshFull()
        timer = Timer.scheduledTimer(withTimeInterval: fastInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        if let last = lastFullScan, Date().timeIntervalSince(last) >= fullInterval {
            refreshFull()
        } else {
            refreshFast()
        }
    }

    /// Shows a report without scanning (snapshot rendering, previews).
    public func show(_ r: Report) {
        full = r
        report = r
        lastFullScan = Date()
        lastFastScan = Date()
    }

    public func refreshFast() {
        guard !fastRunning, !fullScanning else { return }
        fastRunning = true
        let gen = generation
        var opts = ScanOptions(claudeDir: claudeDir, projectsDir: nil, days: 0,
                               now: Date().timeIntervalSince1970, includeLeftovers: false)
        opts.cache = cache
        Task.detached(priority: .utility) {
            let r = Scanner.run(opts)
            await MainActor.run {
                self.fastRunning = false
                guard gen == self.generation else { return }
                self.report = Merge.step(full: &self.full, fast: r)
                self.lastFastScan = Date()
            }
        }
    }

    public func refreshFull() {
        guard !fullScanning else { return }
        fullScanning = true
        generation += 1
        var opts = ScanOptions(claudeDir: claudeDir, projectsDir: projectsDir, days: 14,
                               now: Date().timeIntervalSince1970, includeLeftovers: true)
        opts.cache = cache
        opts.pruneCache = true
        Task.detached(priority: .utility) {
            let r = Scanner.run(opts)
            await MainActor.run {
                self.fullScanning = false
                self.full = r
                self.report = r
                self.lastFullScan = Date()
                self.lastFastScan = Date()
            }
        }
    }
}
