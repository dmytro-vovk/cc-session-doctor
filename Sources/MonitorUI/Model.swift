import Foundation
import SessionMonitorCore

/// What the menu bar icon shows: only things that need action now.
/// Idle sessions are not counted (most sessions are idle most of the time).
public struct Badge: Equatable {
    public var waiting: Int
    public var stuck: Int
    public var loaded: Bool
    /// Live sessions could not all be read: the counts are what was read (nothing, if the folder was unreadable).
    public var unreadable: Bool

    public init(_ r: Report?) {
        loaded = r != nil
        unreadable = r?.stats.sessionsDirError != nil
        waiting = r?.needsYou.filter { $0.status == "waiting" }.count ?? 0
        stuck = r?.backgroundTasks.filter { $0.state == .stuck }.count ?? 0
    }

    public var count: Int { waiting + stuck }
    public var title: String { count > 0 ? "\(count)" : "" }
    public var symbol: String {
        if !loaded { return "hourglass" }
        if unreadable { return "exclamationmark.triangle" }
        return count > 0 ? "exclamationmark.bubble" : "bubble.left.and.bubble.right"
    }
}

public enum Merge {
    /// Combines the last full scan (history, leftovers) with a newer live-only scan.
    /// The fast scan is authoritative for anything about live sessions.
    public static func combine(full: Report?, fast: Report,
                               resolve: (String) -> String = WorktreeInspector.resolved) -> Report {
        var r = fast
        guard let full else { return r }
        // A live session whose transcript was not read says nothing about its health (same rule as `step`).
        let liveIds = Set(fast.live.filter(\.transcriptFound).map(\.sessionId))
        let unreadLiveIds = Set(fast.live.filter { !$0.transcriptFound }.map(\.sessionId))
        let fastIds = Set(fast.health.map(\.sessionId))
        // Sessions no longer live: their tasks are not tracked any more, so drop stuck_task.
        let past = full.health
            .filter { !liveIds.contains($0.sessionId) && !fastIds.contains($0.sessionId) }
            .map { h -> SessionHealth in
                var h = h
                // Live but unread: its old entry stands as is (still live, stuck_task kept).
                if unreadLiveIds.contains(h.sessionId) { h.live = true; return h }
                h.live = false
                h.flags.removeAll { $0.kind == "stuck_task" }
                return h
            }
            .filter { !$0.flags.isEmpty || unreadLiveIds.contains($0.sessionId) }
        r.health = (fast.health + past).sorted(by: healthOrder)
        r.leftovers = full.leftovers.map {
            relabel($0, liveCwds: fast.live.compactMap(\.cwd), liveUnknown: fast.stats.sessionsDirError != nil,
                    sessionCwds: fast.live.flatMap { $0.cwds ?? [] }, resolve: resolve)
        }
        r.windowDays = full.windowDays
        // Fast scans only read live transcripts, so this count only exists in the full scan. It needs the
        // full live list: while the fast scan's is incomplete, which sessions ended is unknown.
        r.stats.openTasksInEndedSessions = fast.stats.sessionsDirError == nil ? full.stats.openTasksInEndedSessions : 0
        return r
    }

    /// `combine`, then keeps any live-session blockers it added in `full`, so they survive
    /// later fast scans until the next full scan brings fresh git facts.
    public static func step(full: inout Report?, fast: Report,
                            resolve: (String) -> String = WorktreeInspector.resolved) -> Report {
        let r = combine(full: full, fast: fast, resolve: resolve)
        if full != nil, let l = r.leftovers { full?.leftovers = l }
        // Sessions that started after the full scan: keep their health, so once they exit `combine`
        // finds it as a past session instead of losing the flags until the next full scan.
        // Every live session is re-read by the fast scan, so its old entry goes even when its flags
        // cleared (`fast.health` has only flagged sessions); a stale one would come back on exit.
        if let old = full?.health {
            // A live session whose transcript could not be read this time says nothing: keep its entry.
            let ids = Set(fast.live.filter(\.transcriptFound).map(\.sessionId)).union(fast.health.map(\.sessionId))
            full?.health = old.filter { !ids.contains($0.sessionId) } + fast.health
        }
        return r
    }

    /// A full scan that just finished may not have seen a session that started (and exited) after the scan
    /// began; `Merge.step` had folded its health into the old `full`. Rules:
    /// - a session only in the old full is carried only if its transcript was created after the scan
    ///   started (`bornAfter(transcriptPath)`: the scan could not have listed it). One the scan did read and
    ///   found clean has no health entry in the new report, and must not come back from the old one;
    /// - a session in both keeps the newer entry by `lastActivity` (the old one wins only if strictly newer).
    public static func carryOver(oldFull: Report?, newFull: Report, since: Double,
                                 bornAfter: (String) -> Bool) -> Report {
        guard let old = oldFull?.health else { return newFull }
        var r = newFull
        var byId = Dictionary(r.health.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        var carried: [SessionHealth] = []
        for o in old {
            if let n = byId[o.sessionId] {
                if (o.lastActivity ?? 0) > (n.lastActivity ?? 0) { byId[o.sessionId] = o }
            } else if let p = o.transcriptPath, bornAfter(p) {
                carried.append(o)
            }
        }
        r.health = (r.health.map { byId[$0.sessionId] ?? $0 } + carried).sorted(by: healthOrder)
        return r
    }

    static func healthOrder(_ a: SessionHealth, _ b: SessionHealth) -> Bool {
        (a.live ? 1 : 0, a.lastActivity ?? 0) > (b.live ? 1 : 0, b.lastActivity ?? 0)
    }

    /// Adds the live-session blocker for sessions started since the full scan, so a worktree
    /// someone just started working in stops showing as safe. Never removes it: a session that
    /// ended may have left changes only a new full scan (fresh git facts) can see.
    /// With `liveUnknown` (the fast scan could not read the sessions folder or a file in it) every
    /// worktree also gets `live_sessions_unknown`, since any of them may be in use; the sessions that
    /// were read still add `live_session`. Like `live_session` it stays
    /// until the next full scan: sessions may have run unseen meanwhile.
    /// `resolve` is `realpath` in production (which can block on a stalled mount); the app passes a
    /// lookup precomputed off the main actor.
    static func relabel(_ l: Leftovers, liveCwds: [String], liveUnknown: Bool = false,
                        sessionCwds: [String] = [], resolve: (String) -> String = WorktreeInspector.resolved) -> Leftovers {
        var l = l
        let cwds = liveCwds.map(resolve)
        let used = sessionCwds.map(resolve)
        l.worktrees = l.worktrees.map { w in
            var w = w
            guard !w.blockers.contains("git_error") else { return w }
            if liveUnknown && !w.blockers.contains("live_sessions_unknown") {
                // The sessions that were read still count (a folder can be readable but one file not).
                w.blockers = WorktreeSafety.ordered(w.blockers + ["live_sessions_unknown"])
            }
            let wp = resolve(w.path)
            let inside = { (c: String) in c == wp || c.hasPrefix(wp + "/") }
            if !w.blockers.contains("live_session"), cwds.contains(where: inside) {
                w.liveSession = true
                w.blockers = WorktreeSafety.ordered(w.blockers + ["live_session"])
            } else if !w.blockers.contains("live_session"), !w.blockers.contains("in_use_by_session"), used.contains(where: inside) {
                w.blockers = WorktreeSafety.ordered(w.blockers + ["in_use_by_session"])
            }
            return w
        }
        l.worktrees = Leftovers.ordered(l.worktrees) // a newly blocked worktree leaves the safe group
        l.safeWorktreeBytes = l.worktrees.filter(\.safeToRemove).reduce(0) { $0 + ($1.sizeBytes ?? 0) }
        return l
    }
}

public enum Fmt {
    public static func duration(_ seconds: Double?) -> String { DurationText.short(seconds) }

    public static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    public static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    /// 999, 966K, 1.3M, 1.2B
    public static func tokens(_ n: Int) -> String { TokenCount.short(n) }

    /// Seconds since the report was generated (never negative). Ages in the report are as of
    /// `generatedAt`; adding this keeps them moving between scans.
    public static func elapsed(_ r: Report, now: Double) -> Double {
        max(0, now - (ISOTime.parse(r.generatedAt) ?? now))
    }

    /// `repo › worktree` for Claude worktrees, else the path with `~` for home.
    public static func path(_ p: String?, home: String = NSHomeDirectory()) -> String {
        guard let p, !p.isEmpty else { return "?" }
        let parts = p.components(separatedBy: "/.claude/worktrees/")
        if parts.count == 2 {
            let repo = (parts[0] as NSString).lastPathComponent
            let wt = parts[1].split(separator: "/").first.map(String.init) ?? parts[1]
            return "\(repo) › \(wt)"
        }
        return PathText.tilde(p, home: home)
    }
}
