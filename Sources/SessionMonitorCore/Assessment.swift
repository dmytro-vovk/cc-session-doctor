import Foundation

/// Starting thresholds from the 3 Dec 2026 research (14-day distribution). Tune once it runs.
public struct Thresholds: Codable, Sendable {
    public var activeGapSeconds: Double = 30 * 60
    public var longSessionActiveSeconds: Double = 8 * 3600
    public var contextBloatTokens = 800_000
    public var compactionChurn = 2
    public var cacheRebuildTokens = 200_000
    public var subagentHeavyCount = 100
    /// A task is stuck when older than this AND its output file has not changed for this long.
    public var stuckTaskSeconds: Double = 30 * 60
    public init() {}
}

public struct OutputFileState: Codable, Sendable, Equatable {
    public var mtime: Double
    public var size: Int64
    public init(mtime: Double, size: Int64) { self.mtime = mtime; self.size = size }

    public static func stat(_ path: String?) -> OutputFileState? {
        guard let path, let a = try? FileManager.default.attributesOfItem(atPath: path),
              let m = a[.modificationDate] as? Date else { return nil }
        return OutputFileState(mtime: m.timeIntervalSince1970, size: (a[.size] as? NSNumber)?.int64Value ?? 0)
    }
}

public enum TaskState: String, Codable, Sendable {
    case running, stuck, unknown
    /// The owning session is no longer live.
    case sessionEnded = "session_ended"
}

public enum TaskAssessment {
    /// Stuck = long-running with no output growth. A missing notification alone is not the signal,
    /// and without output information the answer is "unknown", never a guess.
    public static func state(_ t: BackgroundTask, sessionAlive: Bool, output: OutputFileState?,
                             now: Double, thresholds: Thresholds) -> TaskState {
        guard sessionAlive else { return .sessionEnded }
        guard let output else { return .unknown }
        let age = t.startedAt.map { now - $0 } ?? 0
        let idle = now - output.mtime
        return age > thresholds.stuckTaskSeconds && idle > thresholds.stuckTaskSeconds ? .stuck : .running
    }
}

public struct HealthFlag: Codable, Sendable, Equatable {
    public var kind: String
    public var detail: String
}

public enum TokenCount {
    /// 999, 966K, 1.3M, 1.2B (tenths rounded half-up).
    public static func short(_ n: Int) -> String {
        let millionTenths = (Double(n) / 100_000).rounded()
        if millionTenths >= 10_000 { return String(format: "%.1fB", (Double(n) / 100_000_000).rounded() / 10) }
        if n >= 1_000_000 { return String(format: "%.1fM", millionTenths / 10) }
        if n >= 1_000 { return "\(n / 1_000)K" }
        return "\(n)"
    }
}

public enum Health {
    public static func flags(for s: TranscriptSummary, stuckTasks: Int, thresholds th: Thresholds) -> [HealthFlag] {
        var f: [HealthFlag] = []
        if s.activeSeconds > th.longSessionActiveSeconds {
            f.append(.init(kind: "long_session", detail: String(format: "%.1f h active", s.activeSeconds / 3600)))
        }
        if s.maxContextTokens > th.contextBloatTokens {
            f.append(.init(kind: "context_bloat", detail: "max context \(TokenCount.short(s.maxContextTokens))"))
        }
        if s.compactions >= th.compactionChurn {
            f.append(.init(kind: "compaction_churn", detail: "\(s.compactions) compactions"))
        }
        if s.cacheRebuilds > 0 {
            f.append(.init(kind: "cache_rebuild",
                           detail: "\(s.cacheRebuilds) request\(s.cacheRebuilds == 1 ? "" : "s") re-cached > \(th.cacheRebuildTokens / 1000)K, max \(s.maxCacheWrite / 1000)K"))
        }
        if s.subagentTokens > s.tokens.total || s.subagentCount > th.subagentHeavyCount {
            f.append(.init(kind: "subagent_heavy", detail: "\(s.subagentCount) subagents, \(s.subagentTokens / 1_000_000)M tokens"))
        }
        if stuckTasks > 0 {
            f.append(.init(kind: "stuck_task", detail: "\(stuckTasks) stuck background task\(stuckTasks == 1 ? "" : "s")"))
        }
        return f
    }
}
