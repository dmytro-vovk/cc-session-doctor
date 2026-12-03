import Foundation

/// One `~/.claude/sessions/<pid>.json` file (undocumented; read tolerantly).
/// Status seen in Claude Code 2.1.334: "idle", "busy", "waiting" (+ `waitingFor`).
public struct LiveSession: Codable, Sendable, Equatable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String?
    public var kind: String?
    public var entrypoint: String?
    public var status: String?
    public var waitingFor: String?
    public var name: String?
    /// Seconds since epoch (the file stores milliseconds).
    public var startedAt: Double?
    public var updatedAt: Double?
    public var statusUpdatedAt: Double?
    public var version: String?

    public static func decode(_ data: Data) -> LiveSession? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pidN = o["pid"] as? NSNumber, let sid = o["sessionId"] as? String else { return nil }
        func s(_ k: String) -> String? { o[k] as? String }
        func ms(_ k: String) -> Double? { (o[k] as? NSNumber).map { $0.doubleValue / 1000 } }
        return LiveSession(pid: pidN.int32Value, sessionId: sid, cwd: s("cwd"), kind: s("kind"),
                           entrypoint: s("entrypoint"), status: s("status"), waitingFor: s("waitingFor"),
                           name: s("name"), startedAt: ms("startedAt"), updatedAt: ms("updatedAt"),
                           statusUpdatedAt: ms("statusUpdatedAt"), version: s("version"))
    }

    /// Reads every `<digits>.json` in the sessions directory. Unreadable files are skipped.
    public static func load(sessionsDir: URL) -> [LiveSession] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sessionsDir.path)) ?? []
        return names.sorted().compactMap { name -> LiveSession? in
            guard name.hasSuffix(".json"), Int32(name.dropLast(5)) != nil,
                  let d = try? Data(contentsOf: sessionsDir.appendingPathComponent(name)) else { return nil }
            return decode(d)
        }
    }
}

public enum ProcessProbe {
    /// True if a process with this PID exists (EPERM still means it exists).
    public static func isAlive(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}

public struct NeedsYouItem: Codable, Sendable, Equatable {
    public var pid: Int32
    public var sessionId: String
    public var name: String?
    public var cwd: String?
    /// `waitingFor` when waiting, else the status ("idle").
    public var reason: String
    public var status: String
    public var waitSeconds: Double?
}

public enum NeedsYou {
    /// Live sessions that are waiting on the user, then idle ones; longest wait first in each group.
    public static func items(live: [LiveSession], isAlive: (Int32) -> Bool, now: Double) -> [NeedsYouItem] {
        let rows = live.compactMap { s -> NeedsYouItem? in
            guard let st = s.status, st == "waiting" || st == "idle", isAlive(s.pid) else { return nil }
            let wait = s.statusUpdatedAt.map { max(0, now - $0) }
            return NeedsYouItem(pid: s.pid, sessionId: s.sessionId, name: s.name, cwd: s.cwd,
                                reason: st == "waiting" ? (s.waitingFor ?? "waiting") : st,
                                status: st, waitSeconds: wait)
        }
        return rows.sorted {
            if ($0.status == "waiting") != ($1.status == "waiting") { return $0.status == "waiting" }
            return ($0.waitSeconds ?? -1) > ($1.waitSeconds ?? -1)
        }
    }
}
